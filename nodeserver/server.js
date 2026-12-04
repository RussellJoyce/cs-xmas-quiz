'use strict';

//Wiring only. The protocol itself lives in protocol.js so that it can be tested without binding ports or reading certificates.

const WebSocketServer = require('ws').Server;
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const https = require('https');
const express = require('express');
const dns = require('native-dns');
const { QuizState, safeSend, clientKeyForConnection, asText } = require('./protocol');
const { WikiCorpus } = require('./wikirace');
const { PickStore } = require('./picks');
const { Trees, treeIdFromUrl } = require('./trees');
const { createFirmwareServer } = require('./firmware');
const log = require('./log');

//Deployment settings live in config.json
const CONFIG_FILE = __dirname + '/config.json';

//The largest message a phone may send. The longest real one is a typed answer, so this is
//generous; without it ws accepts up to 100 MiB, and holds it all in memory, from anyone on the wifi.
//A phone that sends more is disconnected (close code 1009) and reconnects like any other.
const CLIENT_MAX_PAYLOAD = 8 * 1024;

//What /geography will hand out. The same list as GeographyScene.imageExtensions in the quiz software.
const GEOGRAPHY_IMAGE = /^\/[^/]+\.(jpe?g|png|gif)$/i;

//Every port the server listens on
const REQUIRED_PORTS = ['clientWss', 'server', 'leds', 'firmware', 'http', 'https', 'dns'];

//Dev mode allows vcid and serves /test
const DEV_MODE = process.argv.includes('--dev');

//Team picks are kept here so that a restart does not send every phone back to the picker.
//--nostorage holds them in memory only, and the file is neither read nor written.
const PICKS_FILE = __dirname + '/state/picks.json';

//The storage part of a real run's config, from its command line. Kept apart from the
//start-up below so that a test can check what --nostorage gives without opening real ports.
function storageConfig(argv) {
    return { picksFile: argv.includes('--nostorage') ? null : PICKS_FILE };
}

//Checks a parsed config and returns it normalised. Separate from reading the file so the
//rules can be tested against made-up configs without writing over the real one.
function validateDeploymentConfig(file, where) {
    const from = where || 'config';

    if(!file.domain) throw new Error(from + ' has no "domain"');
    if(!file.hostAddress) throw new Error(from + ' has no "hostAddress"');
    if(!file.ports) throw new Error(from + ' has no "ports"');

    const ports = {};
    REQUIRED_PORTS.forEach(function(name) {
        const value = file.ports[name];
        //0 means "let the OS choose", which the tests use. Anything else must be a real port.
        if(!Number.isInteger(value) || value < 0 || value > 65535) {
            throw new Error(from + ' needs an integer 0-65535 for ports.' + name + ', got ' + JSON.stringify(value));
        }
        ports[name] = value;
    });

    //Two servers on one port would surface as EADDRINUSE
    const takenBy = {};
    REQUIRED_PORTS.forEach(function(name) {
        const value = ports[name];
        if(value === 0) return;
        if(takenBy[value]) {
            throw new Error(from + ' uses port ' + value + ' for both "' + takenBy[value] + '" and "' + name + '"');
        }
        takenBy[value] = name;
    });

    //Must match numTeams in the quiz software's Settings.swift.
    if(!Number.isInteger(file.numTeams) || file.numTeams < 1) {
        throw new Error(from + ' needs an integer "numTeams" of at least 1, got ' + JSON.stringify(file.numTeams));
    }

    return { domain: file.domain, hostAddress: file.hostAddress, ports: ports, numTeams: file.numTeams };
}

function loadDeploymentConfig() {
    let file;
    try {
        file = JSON.parse(fs.readFileSync(CONFIG_FILE, 'utf8'));
    } catch(err) {
        throw new Error("Cannot read " + CONFIG_FILE + ": " + err.message);
    }
    //Applied before validation so an override is checked like anything else.
    if(process.env.QUIZ_DOMAIN) file.domain = process.env.QUIZ_DOMAIN;
    if(process.env.QUIZ_HOST_ADDRESS) file.hostAddress = process.env.QUIZ_HOST_ADDRESS;
    return validateDeploymentConfig(file, CONFIG_FILE);
}

function defaultConfig(overrides) {
    const deployment = loadDeploymentConfig();
    const cfg = Object.assign({
        dnsHostname: deployment.domain,
        hostAddress: deployment.hostAddress,
        clientWssPort: deployment.ports.clientWss,  //Buzzer clients, over TLS. The only client transport.
        serverPort: deployment.ports.server,        //The quiz software
        ledsPort: deployment.ports.leds,            //The LED controllers
        firmwarePort: deployment.ports.firmware,    //Tree firmware updates, plain HTTP
        httpPort: deployment.ports.http,            //Probably 80
        httpsPort: deployment.ports.https,          //Probably 443
        dnsPort: deployment.ports.dns,              //Probably 53
        staticDir: __dirname + '/static',
        firmwareDir: __dirname + '/firmware',
        testDir: __dirname + '/test',
        wikiDir: __dirname + '/static/wiki',
        geographyDir: path.join(__dirname, '../Questions/Geography'),
        numTeams: deployment.numTeams,
        dev: DEV_MODE,

        //Off unless asked for. Only a real run (below) asks, so no test can ever touch the real file.
        picksFile: null,

        //Two bind addresses
        //the https listeners are explicitly IPv4, while the bare WebSocket servers are left
        //unbound so they get a dual-stack IPv6 socket and accept IPv6 clients too.
        bindAddress: "0.0.0.0",
        wsBindAddress: undefined
    }, overrides);

    //Certificates for SSL. Pass certs: null to run without TLS (the ws-only test setup).
    if(!cfg.hasOwnProperty('certs')) {
        cfg.certs = {
            key: 'certs/live/' + cfg.dnsHostname + '/privkey.pem',
            cert: 'certs/live/' + cfg.dnsHostname + '/fullchain.pem'
        };
    }
    return cfg;
}

function readCerts(certs) {
    return {
        key: fs.readFileSync(certs.key, 'utf8'),
        cert: fs.readFileSync(certs.cert, 'utf8')
    };
}


const DAY_MS = 24 * 60 * 60 * 1000;

//Reads the certificate and reports how long it has left
function certStatus(certs) {
    if(!certs) return null;
    try {
        //X509Certificate takes the leaf from a fullchain, which is the one that expires first.
        const cert = new crypto.X509Certificate(fs.readFileSync(certs.cert));
        const validTo = new Date(cert.validTo);
        if(isNaN(validTo.getTime())) return null;
        return {
            subject: cert.subject,
            validTo: validTo,
            //Positive means days left, negative means days since it expired.
            days: Math.floor((validTo.getTime() - Date.now()) / DAY_MS)
        };
    } catch(err) {
        return { error: err.message };
    }
}

function certMessages(status) {
    if(!status) return ["Certificate: not configured, so TLS is off"];
    if(status.error) return ["*** Certificate: could not be read (" + status.error + ")"];

    const when = status.validTo.toISOString().slice(0, 10);
    if(status.days < 0) {
        return ["*** CERTIFICATE EXPIRED " + (-status.days) + " days ago, on " + when, "*** Fix with:  ./renew-cert.sh"];
    }
    return ["Certificate valid for another " + status.days + " days (until " + when + ")"];
}

//Every listener announces itself in the same shape when it actually binds
function listenLine(name, port, what) {
    const column = (s, width) => (s.length >= width ? s + ' ' : s + ' '.repeat(width - s.length));
    return 'listen  ' + column(name, 6) + column(String(port), 6) + what;
}

function logCertStatus(certs) {
    const status = certStatus(certs);
    const bad = Boolean(status && (status.error || status.days < 0));
    certMessages(status).forEach(line => (bad ? log.bootError(line) : log.boot(line)));
    return status;
}

function loadWikiCorpus(dir) {
    let corpus = null;
    try {
        corpus = WikiCorpus.load(dir);
    } catch(err) {
        log.bootError('*** wiki corpus at ' + dir + ' could not be read: ' + err.message);
        return null;
    }
    if(corpus) {
        log.boot('wiki corpus: ' + corpus.size.toLocaleString() + ' articles');
    } else {
        log.boot('wiki corpus: none at ' + dir + ', so the wikirace round is unavailable');
    }
    return corpus;
}

//The four WebSocket servers plus the protocol state they share.
function startWebsocketServers(overrides) {
    const cfg = defaultConfig(overrides);
    const wikiCorpus = loadWikiCorpus(cfg.wikiDir);

    //Buzzer clients arrive over wss and nowhere else.
    let wclientHttpsServer = null;
    let wclient = null;
    if(cfg.certs) {
        wclientHttpsServer = https.createServer(readCerts(cfg.certs));
        wclient = new WebSocketServer({ server: wclientHttpsServer, maxPayload: CLIENT_MAX_PAYLOAD });
        wclientHttpsServer.listen(cfg.clientWssPort, cfg.bindAddress);
    }

    const wserver = new WebSocketServer({ port: cfg.serverPort, host: cfg.wsBindAddress });
    const wleds = new WebSocketServer({ port: cfg.ledsPort, host: cfg.wsBindAddress });
    //Tree firmware updates are for the workshop, not the night: a quiz started without --dev
    //opens no firmware port, so it cannot fail to start over one, and drops 'ltu'.
    const firmware = cfg.dev ? createFirmwareServer(cfg.firmwareDir) : null;
    if(firmware) firmware.listen(cfg.firmwarePort, cfg.bindAddress);
    const clientServers = wclient ? [wclient] : [];

    const trees = new Trees();
    const state = new QuizState({
        toClients: function(message) {
            state.teamSockets().forEach(c => safeSend(c, message));
        },
        toServers: function(message) {
            wserver.clients.forEach(c => safeSend(c, message));
        },
        toLeds: function(message) {
            wleds.clients.forEach(c => { if(!trees.has(c)) safeSend(c, message); });
        },
        toTrees: function(message) {
            trees.broadcast(message);
        }
    }, { numTeams: cfg.numTeams, wikiCorpus: wikiCorpus,
         store: cfg.picksFile ? new PickStore(cfg.picksFile) : null });

    //The trees are told this port with each update command. Port 0 (the tests) is only known
    //once the server is listening. Without a firmware server it stays null, and 'ltu' is dropped.
    if(firmware) firmware.on('listening', function() { state.firmwarePort = firmware.address().port; });

    //Every socket needs an 'error' listener. `who` may be a function, so that a client is
    //named by whatever it is called at the time of the error: it may have claimed a team
    //since it connected, and the log should follow it.
    function guard(ws, who) {
        ws.on('error', function(err) {
            log.error(typeof who === 'function' ? who() : who, null, null,
                      'socket error: ' + err.message + (err.code ? ' (' + err.code + ')' : ''));
        });
    }

    wserver.on('connection', function(ws) {
        log.info('quiz', null, null, 'quiz software connected');
        guard(ws, 'quiz');
        safeSend(ws, 'connected');
        ws.on('message', message => state.handleServerMessage(message));
    });

    //The string and the trees share this port. A tree says so with ?tree=<id> on the URL.
    wleds.on('connection', function(ws, req) {
        const treeId = treeIdFromUrl(req && req.url);
        if(treeId) {
            guard(ws, 'tree ' + treeId);
            state.sendTreeState(ws);
            trees.add(ws, treeId);
            log.info('trees', null, null, 'tree ' + treeId + ' connected, ' + trees.order().length +
                     ' now: ' + trees.order().join(' '));
            ws.on('close', function() {
                trees.remove(ws);
                log.info('trees', null, null, 'tree ' + treeId + ' disconnected, ' +
                         trees.order().length + ' left');
            });
        } else {
            log.info('leds', null, null, 'LED controller connected, set to Megamas (a01)' +
                     (state.lastLedTeamCount ? ' and ' + state.lastLedTeamCount : ''));
            guard(ws, 'leds');
            state.sendLedState(ws);
        }
        ws.on('message', message => safeSend(ws, asText(message)));
    });

    //Are we being asked to connect as the quiz software, for testing? The test harness adds ?quiz to the URL.
    function isQuizHarness(url) {
        try {
            return new URL(url || '/', 'http://localhost').searchParams.has('quiz');
        } catch(err) {
            return false;
        }
    }

    function handleClientConnection(ws, req) {
        if(cfg.dev && isQuizHarness(req.url)) {
            log.info('quiz', null, null, 'test harness connected as the quiz software');
            guard(ws, 'quiz');
            safeSend(ws, 'connected');
            ws.on('message', message => state.handleServerMessage(message));
            return;
        }

        const ip = req.connection.remoteAddress;
        const key = clientKeyForConnection(ip, req.url, cfg.dev);

        guard(ws, () => state.label(key));
        state.addClient(key, ws);
        ws.on('message', message => state.handleClientMessage(key, ws, message));
    }
    clientServers.forEach(function(s) {
        s.on('connection', (ws, req) => handleClientConnection(ws, req));
    });

    function guardServer(s, what) {
        s.on('error', function(err) {
            if(err.code == 'EADDRINUSE' || err.code == 'EACCES') {
                log.bootError('FATAL: cannot listen for ' + what + ': ' + err.message);
                process.exit(1);
            }
            log.error('srv', null, null, what + ' listener: ' + err.message);
        });
    }
    //Announced from the 'listening' event rather than from the config, so the line is proof
    //that the socket bound, and so that a test asking for port 0 reports what it actually got.
    function announce(s, name, what) {
        s.on('listening', function() {
            const addr = s.address();
            log.boot(listenLine(name, addr ? addr.port : '?', what));
        });
    }
    if(wclientHttpsServer) announce(wclientHttpsServer, 'wss', 'clients over TLS');
    announce(wserver, 'quiz', 'quiz software');
    announce(wleds, 'leds', 'LED controllers');
    if(firmware) announce(firmware, 'firmware', 'tree firmware over http');

    guardServer(wserver, "the quiz software");
    guardServer(wleds, "the LEDs");
    if(firmware) guardServer(firmware, "tree firmware");
    if(wclient) guardServer(wclient, "wss clients");
    if(wclientHttpsServer) guardServer(wclientHttpsServer, "the wss listener");

    //listen() is asynchronous, so address() is null until the server is up. Tests that ask
    //for port 0 need to await ready() before they can find out what they actually got.
    function listening(s) {
        return new Promise(function(resolve) {
            if(s.address()) resolve(); else s.once('listening', resolve);
        });
    }

    return {
        state: state,
        trees: trees,
        servers: { wclient, wserver, wleds, firmware },
        ready: function() {
            const waiting = [wserver, wleds, firmware].filter(Boolean).map(listening);
            if(wclientHttpsServer) waiting.push(listening(wclientHttpsServer));
            return Promise.all(waiting);
        },
        ports: function() {
            return {
                clientWss: wclientHttpsServer ? wclientHttpsServer.address().port : null,
                server: wserver.address().port,
                leds: wleds.address().port,
                firmware: firmware ? firmware.address().port : null
            };
        },
        close: function(cb) {
            const closeables = [wserver, wleds, firmware].filter(Boolean);
            if(wclient) closeables.push(wclient);
            let remaining = closeables.length + (wclientHttpsServer ? 1 : 0);
            const done = () => { if(--remaining <= 0 && cb) cb(); };
            //A tree's download may still be open; don't wait for it
            if(firmware) firmware.closeAllConnections();
            closeables.forEach(s => s.close(done));
            if(wclientHttpsServer) wclientHttpsServer.close(done);
        }
    };
}

//HTTP exists only to send browsers to HTTPS
function startWebServers(overrides) {
    const cfg = defaultConfig(overrides);

    const redirector = express();
    redirector.get('*', function(req, res) {
        res.redirect('https://' + req.headers.host + req.url);
    });
    const http = redirector.listen(cfg.httpPort, cfg.bindAddress, function() {
        log.boot(listenLine('http', cfg.httpPort, 'redirects everything to https'));
    });
    guardWebServer(http, 'the http redirect');

    const app = express();
    //no-cache makes browsers check every load
    const noCache = { setHeaders: function(res) { res.setHeader('Cache-Control', 'no-cache'); } };
    //The answers file sits in the same folder, so only images are handed out
    app.use('/geography', function(req, res, next) {
        if(GEOGRAPHY_IMAGE.test(req.path)) next(); else res.sendStatus(404);
    }, express.static(cfg.geographyDir, noCache));
    app.use(express.static(cfg.staticDir, noCache));
    if(cfg.dev) {
        app.use('/test', express.static(cfg.testDir));
    }
    const server = https.createServer(readCerts(cfg.certs), app);
    server.listen(cfg.httpsPort, cfg.bindAddress, function() {
        log.boot(listenLine('https', cfg.httpsPort,
                            cfg.dev ? 'the buzzer web app, and /test' : 'the buzzer web app'));
    });
    guardWebServer(server, 'the https server');

    return { http, server };
}

//a port that cannot be bound should name itself and stop
function guardWebServer(s, what) {
    s.on('error', function(err) {
        if(err.code == 'EADDRINUSE' || err.code == 'EACCES') {
            log.bootError('FATAL: cannot listen for ' + what + ': ' + err.message);
            if(err.code == 'EACCES') log.bootError('(ports below 1024 need root)');
            process.exit(1);
        }
        log.error('srv', null, null, what + ': ' + err.message);
    });
}

function logDevMode(dev) {
    if(dev) log.bootError('Server is running in development mode');
    return dev;
}

// DNS server because hey why not?
function startDnsServer(overrides) {
    const cfg = defaultConfig(overrides);

    const dnsserver = dns.createServer();
    dnsserver.on('request', function (request, response) {
        //Every phone joining the wifi asks, so this only appears at QUIZ_LOG=debug, where
        //it answers "is the phone even reaching us?".
        const asked = request.question && request.question[0];
        log.debug('dns', null, null, 'request for ' + (asked ? asked.name : 'nothing'));
        response.answer.push(
            dns.A({
                //name: request.question[0].name,
                name: cfg.dnsHostname,
                address: cfg.hostAddress,
                ttl: 10}));
        response.send();
    });
    dnsserver.on('error', function (err, buff, req, res) {
        log.error('srv', null, null, 'dns: ' + (err.stack || err.message));
    });
    dnsserver.on('listening', function () {
        log.boot(listenLine('dns', cfg.dnsPort, cfg.dnsHostname + ' → ' + cfg.hostAddress));
    });
    dnsserver.serve(cfg.dnsPort);
    return dnsserver;
}

module.exports = { startWebsocketServers, startWebServers, startDnsServer, defaultConfig,
                   loadDeploymentConfig, validateDeploymentConfig, REQUIRED_PORTS,
                   certStatus, certMessages, logCertStatus, logDevMode, CONFIG_FILE, PICKS_FILE,
                   CLIENT_MAX_PAYLOAD, storageConfig };

//Only start listening when run directly, so that tests can require this file.
if(require.main === module) {
    const cfg = defaultConfig();
    log.boot('quiz server starting...');
    log.boot('serving ' + cfg.dnsHostname + ' → ' + cfg.hostAddress + ' for ' + cfg.numTeams + ' teams');
    logDevMode(cfg.dev);
    if(!cfg.certs) log.bootError('*** no certificates configured');
    const storage = storageConfig(process.argv);
    if(!storage.picksFile) log.boot('team picks: --nostorage, so held in memory only and lost on restart');
    startWebsocketServers(storage);
    startWebServers();
    startDnsServer();
    logCertStatus(cfg.certs);
}

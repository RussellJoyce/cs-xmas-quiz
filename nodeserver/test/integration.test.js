'use strict';

//End-to-end over real WebSockets on ephemeral ports. These cover the wiring that the
//protocol unit tests deliberately stub out: URL/vcid parsing, the client server, and
//messages actually crossing between a client and the quiz software.
//
//Clients speak wss and nothing else, so every one of these runs over TLS against a
//throwaway self-signed certificate (see helpers.testCerts). That is the point rather than
//an inconvenience: the transport under test is the transport the phones use.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert');
const WebSocket = require('ws');
const net = require('net');
const tls = require('tls');
const https = require('https');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const os = require('os');

const { startWebsocketServers, startWebServers, defaultConfig, logDevMode,
        CLIENT_MAX_PAYLOAD } = require('../server');
const { muteLogs, captureLogs, testCerts } = require('./helpers');
const log = require('../log');

//A client socket that buffers what it receives so a test can await messages in order.
//The certificate is self-signed and issued for a name we are not using, so the name check
//is off; what is being tested here is the wiring, not the certificate. cert.test.js is
//what has an opinion about the real one.
function connect(port, query) {
    return wrap(new WebSocket('wss://127.0.0.1:' + port + (query || ''),
                              { rejectUnauthorized: false }));
}

//The quiz software and the LED controllers are not clients: they sit on the quiz laptop
//and on the LED boards, on the wired side of the server, and their ports are plain ws in
//production as well. Only the phones' transport moved to TLS-only.
function connectPlain(port, query) {
    return wrap(new WebSocket('ws://127.0.0.1:' + port + (query || '')));
}

function wrap(ws) {
    const received = [];
    const waiting = [];
    ws.on('message', function(data) {
        const msg = data.toString();
        const w = waiting.shift();
        if(w) w(msg); else received.push(msg);
    });
    ws.next = function(timeoutMs) {
        if(received.length) return Promise.resolve(received.shift());
        return new Promise((resolve, reject) => {
            const timer = setTimeout(() => reject(new Error('timed out waiting for a message')),
                                     timeoutMs || 2000);
            waiting.push(m => { clearTimeout(timer); resolve(m); });
        });
    };
    //Resolves once several messages have arrived, in order.
    ws.nextN = async function(n) {
        const out = [];
        for(let i = 0; i < n; i++) out.push(await ws.next());
        return out;
    };
    ws.opened = new Promise(resolve => ws.on('open', resolve));
    return ws;
}

//Nothing should arrive on this socket. Give it a moment to prove it.
function expectSilence(ws, ms) {
    return new Promise(resolve => setTimeout(resolve, ms || 150))
        .then(() => ws.next(1).then(
            m => { throw new Error('unexpected message: ' + m); },
            () => {}));
}


//Speaks the WebSocket handshake by hand so that we can then send a frame the ws library
//would never produce. Resolves once the bad frame has gone out.
//
//`secure` picks the transport: the client port is TLS, while the quiz software and LED
//ports are plain, so a raw socket has to know which it is talking to.
function sendMalformedFrame(port, frame, secure) {
    return new Promise(function(resolve, reject) {
        const open = secure
            ? cb => tls.connect({ port: port, host: '127.0.0.1', rejectUnauthorized: false }, cb)
            : cb => net.connect(port, '127.0.0.1', cb);
        const sock = open(function() {
            sock.write('GET /?vcid=malformed HTTP/1.1\r\n' +
                       'Host: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n' +
                       'Sec-WebSocket-Key: ' + crypto.randomBytes(16).toString('base64') + '\r\n' +
                       'Sec-WebSocket-Version: 13\r\n\r\n');
        });
        let done = false;
        sock.on('data', function(d) {
            if(!done && d.toString().includes(' 101 ')) {
                done = true;
                sock.write(frame);
                setTimeout(function() { sock.destroy(); resolve(); }, 150);
            }
        });
        sock.on('error', function(err) { if(!done) reject(err); });
        setTimeout(() => reject(new Error('no handshake from port ' + port)), 2000);
    });
}

//FIN + text opcode, payload length 3, MASK bit clear. RFC 6455 requires client frames to
//be masked, so ws rejects this with WS_ERR_EXPECTED_MASK and emits 'error' on the socket.
const UNMASKED_FRAME = Buffer.from([0x81, 0x03, 0x61, 0x62, 0x63]);
//Opcode 0x0b is reserved and must be rejected too.
const RESERVED_OPCODE_FRAME = Buffer.from([0x8b, 0x80, 0x00, 0x00, 0x00, 0x00]);

describe('over real sockets', () => {
    let handle, ports, unmute;

    before(async () => {
        unmute = muteLogs();
        //Port 0 lets the OS pick, so a running production server is never in the way.
        //dev: true, because these tests give their clients names and the server only
        //believes a client about its name in development mode.
        handle = startWebsocketServers({
            certs: testCerts(),
            dev: true,
            clientWssPort: 0, serverPort: 0, ledsPort: 0, firmwarePort: 0,
            bindAddress: '127.0.0.1', wsBindAddress: '127.0.0.1'
        });
        await handle.ready();
        ports = handle.ports();
    });

    after(async () => {
        await new Promise(resolve => handle.close(resolve));
        unmute();
    });

    test('the OS assigned real ports', () => {
        assert.ok(ports.clientWss > 0);
        assert.ok(ports.server > 0);
        assert.ok(ports.leds > 0);
    });

    test('the quiz software is greeted on connect', async () => {
        const quiz = connectPlain(ports.server);
        assert.strictEqual(await quiz.next(), 'connected');
        quiz.close();
    });

    test('the LEDs are given a starting animation on connect', async () => {
        const leds = connectPlain(ports.leds);
        assert.strictEqual(await leds.next(), 'a01');
        leds.close();
    });

    test('a client is sent to the team picker on connect', async () => {
        const c = connect(ports.clientWss, '/?vcid=a');
        assert.strictEqual(await c.next(), 'vipickteam');
        c.close();
    });

    test('vcid separates clients arriving from the same address', async () => {
        //Both are 127.0.0.1; only the vcid tells them apart.
        const a = connect(ports.clientWss, '/?vcid=a');
        const b = connect(ports.clientWss, '/?vcid=b');
        await a.next();
        await b.next();

        a.send('pt1');
        assert.deepStrictEqual(await a.nextN(5), ['ok1', 'vsbuzzer', 'imstart.jpg', 'mo4,A', 'on']);

        //b is a different client, so it can take a different team rather than
        //inheriting a's.
        b.send('pt2');
        assert.strictEqual((await b.nextN(5))[0], 'ok2');

        a.close();
        b.close();
    });

    test('the test harness can speak as the quiz software over wss', async () => {
        //The harness page is served over https, so it cannot open the plain ws quiz port.
        const c = connect(ports.clientWss, '/?vcid=released');
        await c.next();
        c.send('pt9');
        assert.strictEqual((await c.nextN(5))[0], 'ok9');

        const harness = connect(ports.clientWss, '/?quiz');
        assert.strictEqual(await harness.next(), 'connected');
        harness.send('di9');
        assert.strictEqual(await c.next(), 'vipickteam');

        harness.close();
        c.close();
    });

    test('a buzz travels from a client to the quiz software', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();  //'connected'
        const c = connect(ports.clientWss, '/?vcid=buzzer');
        await c.next();
        c.send('pt5');
        await c.nextN(5);

        c.send('zz5');
        assert.strictEqual(await quiz.next(), 'zz5');

        quiz.close();
        c.close();
    });

    test('the quiz software can light one client and not another', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const a = connect(ports.clientWss, '/?vcid=r1');
        const b = connect(ports.clientWss, '/?vcid=r2');
        await a.next(); await b.next();
        a.send('pt7'); await a.nextN(5);
        b.send('pt8'); await b.nextN(5);

        quiz.send('on7');
        assert.strictEqual(await a.next(), 'on');
        await expectSilence(b);

        quiz.close(); a.close(); b.close();
    });

    test('a view change reaches every client holding a team, and not the team picker', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const a = connect(ports.clientWss, '/?vcid=v1');
        const b = connect(ports.clientWss, '/?vcid=v2');
        const picking = connect(ports.clientWss, '/?vcid=v4');
        await a.next(); await b.next();
        assert.strictEqual(await picking.next(), 'vipickteam');
        a.send('pt3'); b.send('pt4');
        await a.nextN(5); await b.nextN(5);

        quiz.send('vinumbers');
        assert.strictEqual(await a.next(), 'vinumbers');
        assert.strictEqual(await b.next(), 'vinumbers');
        //Pulling it onto the round would strand it there with no team.
        await expectSilence(picking);

        //And it becomes the view a later client is dropped into.
        quiz.send('di0');   //no-op, just to order the next assertion after the broadcast
        const late = connect(ports.clientWss, '/?vcid=v3');
        assert.strictEqual(await late.next(), 'vipickteam');
        late.send('pt11');
        assert.deepStrictEqual(await late.nextN(5), ['ok11', 'vsnumbers', 'imstart.jpg', 'mo4,A', 'on']);

        quiz.close(); a.close(); b.close(); late.close(); picking.close();
        //Put the view back for any later test.
        const reset = connectPlain(ports.server);
        await reset.next();
        reset.send('vibuzzer');
        reset.close();
    });

    test('a client that drops and returns keeps its team', async () => {
        const c = connect(ports.clientWss, '/?vcid=sleepy');
        await c.next();
        c.send('pt12');
        await c.nextN(5);

        //Phone sleeps.
        c.close();
        await new Promise(resolve => setTimeout(resolve, 100));

        //Phone wakes up and reconnects with the same identity.
        const again = connect(ports.clientWss, '/?vcid=sleepy');
        const first = await again.next();
        assert.notStrictEqual(first, 'vipickteam', 'must not be sent back to the picker');
        assert.ok(first.startsWith('vs'), 'is put back into the current view');

        again.send('re');
        await again.nextN(3);  //the 'im', 'mo' and 'on' that follow the view
        assert.strictEqual(await again.next(), 'ok12', 'still team 12');
        again.close();
    });

    test('ls reports the teams that are actually playing', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const c = connect(ports.clientWss, '/?vcid=listed');
        await c.next();
        c.send('pt14');
        await c.nextN(5);

        //An idle client that connects but never picks must not appear.
        const idle = connect(ports.clientWss, '/?vcid=idle');
        await idle.next();

        quiz.send('ls');
        const list = await quiz.next();
        assert.ok(list.startsWith('lr'), 'got ' + list);
        assert.ok(list.includes('14'), 'team 14 is listed: ' + list);
        assert.ok(!list.includes('null'), 'no nulls from teamless clients: ' + list);

        quiz.close(); c.close(); idle.close();
    });

    test('LED commands are routed to the LEDs only', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const leds = connectPlain(ports.leds);
        await leds.next();  //'a01'
        const c = connect(ports.clientWss, '/?vcid=nonled');
        await c.next();

        quiz.send('le{"cmd":"setanimation","animation":"rainbow"}');
        assert.strictEqual(await leds.next(), '{"cmd":"setanimation","animation":"rainbow"}');
        await expectSilence(c);

        quiz.close(); leds.close(); c.close();
    });

    test('rubbish over the wire does not bring the server down', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const c = connect(ports.clientWss, '/?vcid=junk');
        await c.next();

        ['', 'a', 'pt', 'onX', 'di', '\u{1f384}', 'x'.repeat(50000)]
            .forEach(m => { quiz.send(m); c.send(m); });

        //Still alive and serving.
        const after = connect(ports.clientWss, '/?vcid=alive');
        assert.strictEqual(await after.next(), 'vipickteam');

        quiz.close(); c.close(); after.close();
    });

    test('an oversized message disconnects only the phone that sent it', async () => {
        const big = connect(ports.clientWss, '/?vcid=oversized');
        const neighbour = connect(ports.clientWss, '/?vcid=neighbour');
        await big.next(); await neighbour.next();
        neighbour.send('pt6');
        assert.strictEqual(await neighbour.next(), 'ok6');
        await neighbour.nextN(4);

        const closed = new Promise(resolve => big.on('close', code => resolve(code)));
        big.send('tt1,' + 'x'.repeat(CLIENT_MAX_PAYLOAD));
        assert.strictEqual(await closed, 1009, 'closed as "message too big"');

        //A message right up to the limit is still fine
        neighbour.send('pi' + 'x'.repeat(CLIENT_MAX_PAYLOAD - 2));
        assert.strictEqual(await neighbour.next(), 'pb');
        neighbour.close();
    });

    //These are the reason every socket needs an 'error' listener: Node throws on an
    //unhandled 'error' event, so before the guards a single bad frame from one phone
    //killed the process and every buzzer in the room. The server runs inside this test
    //process, so if the guard is missing these do not fail politely -- they take the
    //whole test run down, which is the point.
    test('a malformed frame from a client does not kill the server', async () => {
        await sendMalformedFrame(ports.clientWss, UNMASKED_FRAME, true);

        const after = connect(ports.clientWss, '/?vcid=survivor');
        assert.strictEqual(await after.next(), 'vipickteam', 'server still serving clients');
        after.close();
    });

    test('a reserved opcode from a client does not kill the server', async () => {
        await sendMalformedFrame(ports.clientWss, RESERVED_OPCODE_FRAME, true);

        const after = connect(ports.clientWss, '/?vcid=survivor2');
        assert.strictEqual(await after.next(), 'vipickteam');
        after.close();
    });

    test('a malformed frame on the quiz software port does not kill the server', async () => {
        await sendMalformedFrame(ports.server, UNMASKED_FRAME);

        const quiz = connectPlain(ports.server);
        assert.strictEqual(await quiz.next(), 'connected');
        quiz.close();
    });

    test('a malformed frame on the LED port does not kill the server', async () => {
        await sendMalformedFrame(ports.leds, UNMASKED_FRAME);

        const leds = connectPlain(ports.leds);
        assert.strictEqual(await leds.next(), 'a01');
        leds.close();
    });

    test('a client that survives a neighbour\'s bad frame keeps its team', async () => {
        //The blast radius question: one phone misbehaving must not disturb anyone else.
        const c = connect(ports.clientWss, '/?vcid=bystander');
        await c.next();
        c.send('pt13');
        await c.nextN(5);

        await sendMalformedFrame(ports.clientWss, UNMASKED_FRAME, true);

        c.send('re');
        assert.strictEqual(await c.next(), 'ok13');
        c.close();
    });
});


//The phones connect over wss, so the TLS path deserves one end-to-end check. The
//certificates are not in the repository, so this skips on a checkout that has none.
function certsPresent() {
    const cfg = defaultConfig();
    const dir = path.dirname(module.filename);
    return [cfg.certs.key, cfg.certs.cert]
        .every(p => fs.existsSync(path.resolve(dir, '..', p)));
}

//Its own server, because the team count it sends is remembered and replayed to every LED
//controller that connects afterwards, which would leak into the LED tests above.
describe('the LED team count', () => {
    let handle, ports, unmute;

    before(async () => {
        unmute = muteLogs();
        handle = startWebsocketServers({
            certs: testCerts(),
            clientWssPort: 0, serverPort: 0, ledsPort: 0, firmwarePort: 0,
            bindAddress: '127.0.0.1', wsBindAddress: '127.0.0.1'
        });
        await handle.ready();
        ports = handle.ports();
    });

    after(async () => {
        await new Promise(resolve => handle.close(resolve));
        unmute();
    });

    test('an LED controller that connects later is sent the team count', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const early = connectPlain(ports.leds);
        await early.next();  //'a01'
        quiz.send('len07');
        assert.strictEqual(await early.next(), 'n07');

        const late = connectPlain(ports.leds);
        assert.strictEqual(await late.next(), 'a01');
        assert.strictEqual(await late.next(), 'n07');

        quiz.close(); early.close(); late.close();
    });
});

//Its own server, because the tree animation is remembered and replayed like the team count.
describe('the desk trees', () => {
    let handle, ports, unmute;

    before(async () => {
        unmute = muteLogs();
        handle = startWebsocketServers({
            certs: testCerts(),
            clientWssPort: 0, serverPort: 0, ledsPort: 0, firmwarePort: 0,
            bindAddress: '127.0.0.1', wsBindAddress: '127.0.0.1'
        });
        await handle.ready();
        ports = handle.ports();
    });

    after(async () => {
        await new Promise(resolve => handle.close(resolve));
        unmute();
    });

    test('a tree is sent an animation and its place, and is kept apart from the string', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const string = connectPlain(ports.leds);
        assert.strictEqual(await string.next(), 'a01');
        const tree = connectPlain(ports.leds, '/?tree=d62534');
        assert.deepStrictEqual(await tree.nextN(2), ['a01', 'i0001']);

        quiz.send('ltb03');
        assert.strictEqual(await tree.next(), 'b03');
        quiz.send('lea05');
        assert.strictEqual(await string.next(), 'a05');
        await expectSilence(tree);
        await expectSilence(string);

        quiz.close(); string.close(); tree.close();
    });

    test('trees are renumbered as they come and go', async () => {
        //The previous test's tree may not have finished disconnecting on the server's side
        while(handle.trees.order().length) await new Promise(r => setTimeout(r, 10));
        const b = connectPlain(ports.leds, '/?tree=bb0000');
        assert.strictEqual((await b.nextN(2))[1], 'i0001');
        const a = connectPlain(ports.leds, '/?tree=aa0000');
        assert.strictEqual((await a.nextN(2))[1], 'i0002');
        assert.strictEqual(await b.next(), 'i0102');

        a.close();
        assert.strictEqual(await b.next(), 'i0001');
        b.close();
    });
});

//Everything above runs with dev: true, because those tests name their clients. This block
//is the other half: what a client can do to a server started the way a real quiz starts it.
describe('tree firmware updates in development mode', () => {
    let handle, ports, unmute;

    before(async () => {
        unmute = muteLogs();
        handle = startWebsocketServers({
            certs: testCerts(), dev: true,
            clientWssPort: 0, serverPort: 0, ledsPort: 0, firmwarePort: 0,
            bindAddress: '127.0.0.1', wsBindAddress: '127.0.0.1'
        });
        await handle.ready();
        ports = handle.ports();
    });

    after(async () => {
        await new Promise(resolve => handle.close(resolve));
        unmute();
    });

    test('ltu tells the trees to update from the firmware port', async () => {
        assert.ok(ports.firmware > 0);
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const tree = connectPlain(ports.leds, '/?tree=d62534');
        await tree.nextN(2);
        quiz.send('ltu');
        assert.strictEqual(await tree.next(), 'u' + String(ports.firmware).padStart(5, '0'));
        quiz.close(); tree.close();
    });
});

describe('with development mode off', () => {
    let handle, ports, unmute;

    before(async () => {
        unmute = muteLogs();
        //No `dev`, so the server is in the state it is in on the night.
        handle = startWebsocketServers({
            certs: testCerts(),
            clientWssPort: 0, serverPort: 0, ledsPort: 0, firmwarePort: 0,
            bindAddress: '127.0.0.1', wsBindAddress: '127.0.0.1'
        });
        await handle.ready();
        ports = handle.ports();
    });

    after(async () => {
        await new Promise(resolve => handle.close(resolve));
        unmute();
    });

    test('a client can join over wss and claim a team', async () => {
        const ws = connect(ports.clientWss, '/?vcid=ignored');
        assert.strictEqual(await ws.next(), 'vipickteam');
        ws.send('pt1');
        assert.deepStrictEqual(await ws.nextN(5), ['ok1', 'vsbuzzer', 'imstart.jpg', 'mo4,A', 'on']);
        ws.close();
    });

    test('?quiz is ignored, so a phone cannot pose as the quiz software', async () => {
        //It is just another connection from this address, and so is treated as the client
        //the previous test made. The quiz software would have been greeted with 'connected'.
        const ws = connect(ports.clientWss, '/?quiz');
        assert.notStrictEqual(await ws.next(), 'connected');
        ws.close();
    });

    test('vcid is ignored, so one address is one client and therefore one team', async () => {
        //The point of the switch. Without it a single phone could open fourteen tabs,
        //name each one differently and claim every team before anybody else picked.
        //
        //The proof that the name was ignored is that the server welcomes this connection
        //back to the current view instead of offering it the team picker: a client
        //genuinely keyed on 'someoneelse' would be new, and new clients pick a team.
        const impostor = connect(ports.clientWss, '/?vcid=someoneelse');
        assert.deepStrictEqual(await impostor.nextN(4), ['vsbuzzer', 'imstart.jpg', 'mo4,A', 'on']);
        impostor.close();
    });

    test('and the team it lands on is the one the first connection claimed', async () => {
        //Same address, so the same client: asking for the team it already holds is
        //confirmed rather than refused.
        const again = connect(ports.clientWss, '/?vcid=whatever');
        await again.nextN(4);
        again.send('pt1');
        assert.strictEqual(await again.next(), 'ok1');
        again.close();
    });

    test('there is no firmware server, so a busy firmware port cannot stop the quiz starting', () => {
        assert.strictEqual(ports.firmware, null);
        assert.strictEqual(handle.servers.firmware, null);
    });

    test('ltu does not reach the trees', async () => {
        const quiz = connectPlain(ports.server);
        await quiz.next();
        const tree = connectPlain(ports.leds, '/?tree=d62534');
        await tree.nextN(2);
        //Sent in order on one socket, so had the update been forwarded it would arrive first
        quiz.send('ltu');
        quiz.send('ltb03');
        assert.strictEqual(await tree.next(), 'b03');
        quiz.close(); tree.close();
    });
});


//---------------------------------------------------------------------------------------
// The web servers
//---------------------------------------------------------------------------------------

//Fetches a path over https, ignoring the self-signed certificate.
function get(port, path) {
    return new Promise(function(resolve, reject) {
        //agent: false, or the keep-alive socket outlives the request and server.close()
        //never finishes, which hangs the whole run rather than failing anything.
        const req = https.request({ host: '127.0.0.1', port: port, path: path,
                                    agent: false, rejectUnauthorized: false }, function(res) {
            res.resume();
            res.on('end', () => resolve(res.statusCode));
        });
        req.on('error', reject);
        req.end();
    });
}

describe('what the web server hands out', () => {
    let unmute;
    before(() => { unmute = muteLogs(); });
    after(() => { unmute(); });

    //A geography folder as the quiz has it: images, and the answers beside them
    let geographyDir;
    before(() => {
        geographyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'quiz-geography-'));
        for(const file of ['geo1.jpg', 'Mount Fuji.PNG', 'answers.txt', 'notes.md']) {
            fs.writeFileSync(path.join(geographyDir, file), 'x');
        }
    });
    after(() => { fs.rmSync(geographyDir, { recursive: true, force: true }); });

    async function serving(dev) {
        const web = startWebServers({
            certs: testCerts(), dev: dev,
            httpPort: 0, httpsPort: 0, bindAddress: '127.0.0.1', geographyDir
        });
        await new Promise(resolve => {
            if(web.server.listening) resolve(); else web.server.once('listening', resolve);
        });
        return {
            port: web.server.address().port,
            close: () => {
                web.server.close();
                web.http.close();
                //Anything still connected would keep the listener alive.
                web.server.closeAllConnections && web.server.closeAllConnections();
                web.http.closeAllConnections && web.http.closeAllConnections();
            }
        };
    }

    test('the client app is served either way', async () => {
        const s = await serving(false);
        assert.strictEqual(await get(s.port, '/index.html'), 200);
        s.close();
    });

    test('the test harnesses are NOT served to a real quiz', async () => {
        //A room full of phones has no business being able to drive other teams' buttons.
        const s = await serving(false);
        assert.strictEqual(await get(s.port, '/test/multi-client.html'), 404);
        s.close();
    });

    test('development mode serves them at /test', async () => {
        const s = await serving(true);
        assert.strictEqual(await get(s.port, '/test/multi-client.html'), 200);
        s.close();
    });

    test('the geography images are served from the questions folder', async () => {
        const s = await serving(false);
        assert.strictEqual(await get(s.port, '/geography/geo1.jpg'), 200);
        assert.strictEqual(await get(s.port, '/geography/Mount%20Fuji.PNG'), 200);
        assert.strictEqual(await get(s.port, '/geography/geo2.jpg'), 404);
        s.close();
    });

    test('the start image comes from the checkout when the questions have none', async () => {
        const s = await serving(false);
        assert.strictEqual(await get(s.port, '/geography/start.jpg'), 200);
        s.close();
    });

    test('but not the answers that sit beside them, nor anything else there', async () => {
        const s = await serving(false);
        assert.strictEqual(await get(s.port, '/geography/answers.txt'), 404);
        assert.strictEqual(await get(s.port, '/geography/notes.md'), 404);
        assert.strictEqual(await get(s.port, '/geography/'), 404);
        assert.strictEqual(await get(s.port, '/geography/..%2Fanswers.txt'), 404);
        s.close();
    });

    test('development mode does not otherwise change what is served', async () => {
        const s = await serving(true);
        assert.strictEqual(await get(s.port, '/index.html'), 200);
        s.close();
    });
});

describe('the development mode warning', () => {
    test('is one line, and says so plainly', () => {
        const lines = captureLogs('debug');
        logDevMode(true);
        lines.stop();
        assert.strictEqual(lines.length, 1);
        assert.match(lines[0].line, /Server is running in development mode/);
    });

    test('is at error level, so it cannot be missed in a busy log', () => {
        const lines = captureLogs('debug');
        logDevMode(true);
        lines.stop();
        assert.strictEqual(lines[0].level, log.LEVELS.error);
    });

    test('says nothing at all when the server is in its normal state', () => {
        const lines = captureLogs('debug');
        logDevMode(false);
        lines.stop();
        assert.strictEqual(lines.length, 0);
    });
});

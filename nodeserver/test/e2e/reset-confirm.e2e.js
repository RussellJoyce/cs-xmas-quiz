'use strict';

//Reset Round asks "Sure?" when a reset would throw away answers the host cannot get back,
//and needs a second press. Where a reset is just the next question it goes at once.

const assert = require('node:assert');
const { quizScenarios, until } = require('./rig');
const { CATEGORIES } = require('./fixtures');

const NUMBERS = 'quizDisplay.numbersScene';
//Two lines on the button, split by a line separator in the xib
const RESET_TITLE = 'Reset\u2028Round';

const press = quiz => quiz.host.click('resetRound:');
const armed = quiz => quiz.host.read('resetArmed');
const title = async quiz => (await quiz.host.read('resetRoundButton')).title;
const guesses = async (quiz, path) => (await quiz.host.read(path)).filter(g => g !== null).length;

const lapse = quiz => until('the "Sure?" to lapse', async () => (await armed(quiz)) === false, 6000);

const WAVE = 'quizDisplay.wavelengthScene';
const WALL = 'quizDisplay.onlyConnectScene';
const MUSIC_STATUS = async quiz => (await quiz.host.read('musicPanel.trackStatus')).value;

async function roll(quiz) {
    await quiz.host.click('wavelengthPanel.rollButton');
    await quiz.host.click('wavelengthPanel.rollButton');
}

async function guessNumber(quiz, team, value) {
    await quiz.phones[team].answerText(String(value));
    await until('team ' + team + "'s guess in the app", async () =>
        (await quiz.host.read(NUMBERS + '.teamGuesses'))[team - 1] === value);
}

quizScenarios('reset confirm', { teams: 3 }, scenario => {

    scenario('buzzers: a reset goes at once, even with buzzes in', async quiz => {
        await quiz.round('buzzers');
        await quiz.host.setToggle('buzzerSounds', false);
        await quiz.tapped(1, 'zz', quiz.phones[1].buzzer);
        assert.deepStrictEqual(await quiz.host.read('quizDisplay.buzzerScene.buzzes'), [0]);

        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
        assert.deepStrictEqual(await quiz.host.read('quizDisplay.buzzerScene.buzzes'), []);
    });

    scenario('numbers: with nothing in, a reset goes at once', async quiz => {
        await quiz.round('numbers');
        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
    });

    scenario('numbers: with guesses in, the first press asks and keeps them, the second resets', async quiz => {
        await quiz.round('numbers');
        await guessNumber(quiz, 1, 40);

        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        assert.strictEqual(await title(quiz), 'Sure?');
        assert.strictEqual(await guesses(quiz, NUMBERS + '.teamGuesses'), 1, 'the guess survived the first press');

        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
        assert.strictEqual(await title(quiz), RESET_TITLE);
        assert.strictEqual(await guesses(quiz, NUMBERS + '.teamGuesses'), 0);
    });

    scenario('numbers: an unanswered "Sure?" lapses, and the next press asks again', async quiz => {
        await quiz.round('numbers');
        await guessNumber(quiz, 2, 60);

        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        await until('the "Sure?" to lapse', async () => (await armed(quiz)) === false, 6000);
        assert.strictEqual(await title(quiz), RESET_TITLE);

        await press(quiz);
        assert.strictEqual(await armed(quiz), true, 'asked again rather than resetting');
        assert.strictEqual(await guesses(quiz, NUMBERS + '.teamGuesses'), 1);
        await press(quiz);
    });

    scenario('numbers: revealed but not scored still asks; once scored it does not', async quiz => {
        await quiz.round('numbers');
        await quiz.host.set('numbersPanel.actualAnswer', '50');
        await guessNumber(quiz, 1, 40);

        await quiz.host.click('numbersPanel.showAnswers:');
        await press(quiz);
        assert.strictEqual(await armed(quiz), true, 'revealed but not scored');
        await until('the "Sure?" to lapse', async () => (await armed(quiz)) === false, 6000);

        await quiz.host.click('numbersPanel.showAnswers:');
        await until('scoring to finish', () => quiz.host.read(NUMBERS + '.scoringDone'), 15000);
        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
        assert.strictEqual(await guesses(quiz, NUMBERS + '.teamGuesses'), 0);
    });

    scenario('changing round puts a waiting "Sure?" away', async quiz => {
        await quiz.round('numbers');
        await guessNumber(quiz, 3, 90);
        await press(quiz);
        assert.strictEqual(await armed(quiz), true);

        await quiz.round('buzzers');
        assert.strictEqual(await armed(quiz), false);
        assert.strictEqual(await title(quiz), RESET_TITLE);
    });

    scenario('text: an answer not yet revealed makes it ask', async quiz => {
        await quiz.round('text');
        await quiz.phones[1].answerText('paris');
        await until('the answer in the app', async () =>
            (await guesses(quiz, 'quizDisplay.textScene.teamGuesses')) === 1);

        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        await press(quiz);
        assert.strictEqual(await guesses(quiz, 'quizDisplay.textScene.teamGuesses'), 0);
    });

    scenario('categories: a marked answer makes it ask', async quiz => {
        await quiz.host.set('categoriesPanel.questionSelector', CATEGORIES.file);
        await quiz.round('categories');
        await press(quiz);
        assert.strictEqual(await armed(quiz), false, 'nothing marked yet');

        await quiz.host.click('categoriesPanel.answerButtons.' + CATEGORIES.answers.indexOf('Malta'));
        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        assert.strictEqual((await quiz.host.read('quizDisplay.categoriesScene.foundOrder')).length, 1);
        await press(quiz);
        assert.deepStrictEqual(await quiz.host.read('quizDisplay.categoriesScene.foundOrder'), []);
    });


    //--- Wavelength

    scenario('wavelength: a rolled target makes it ask, even before any guess, and the first press keeps it', async quiz => {
        await quiz.round('wavelength');
        await press(quiz);
        assert.strictEqual(await armed(quiz), false, 'nothing rolled yet');

        await roll(quiz);
        const target = (await quiz.host.read('wavelengthPanel.number')).value;
        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        assert.strictEqual((await quiz.host.read('wavelengthPanel.number')).value, target, 'the target survived');

        await press(quiz);
        assert.strictEqual((await quiz.host.read('wavelengthPanel.number')).value, '--');
    });

    scenario('wavelength: a guess makes it ask; once scoring has finished it does not', async quiz => {
        await quiz.round('wavelength');
        const one = quiz.phones[1];
        await one.tapAt(one.waveTrack, 0.5, 0.5);
        await until('the guess in the app', async () => (await guesses(quiz, WAVE + '.teamGuesses')) === 1);
        await press(quiz);
        assert.strictEqual(await armed(quiz), true, 'a guess and no roll');
        await lapse(quiz);

        await roll(quiz);
        await quiz.host.click('wavelengthPanel.reveal:');
        await quiz.host.click('wavelengthPanel.score:');
        await until('scoring to finish', async () => {
            await quiz.host.click('wavelengthPanel.score:');
            return quiz.host.read(WAVE + '.scoringDone');
        }, 20000);

        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
        assert.strictEqual(await guesses(quiz, WAVE + '.teamGuesses'), 0);
    });


    //--- Only Connect

    scenario('only connect: a wall not yet started resets at once', async quiz => {
        await quiz.round('onlyConnect');
        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
    });

    scenario('only connect: a running wall asks, and the first press leaves it running', async quiz => {
        await quiz.round('onlyConnect');
        await quiz.host.click('onlyConnectPanel.startButton');
        await until('the words', async () => (await quiz.phones[1].wallTile('apple').count()) === 1);

        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        assert.strictEqual(await quiz.host.read(WALL + '.phase'), 'running');
        assert.strictEqual(await quiz.phones[1].wallTile('apple').count(), 1, 'the phone kept its wall');

        await press(quiz);
        assert.strictEqual(await quiz.host.read(WALL + '.phase'), 'waiting');
    });

    scenario('only connect: a stopped wall still asks, as the finishing times would go', async quiz => {
        await quiz.round('onlyConnect');
        await quiz.host.click('onlyConnectPanel.startButton');
        await quiz.host.click('onlyConnectPanel.startButton');
        assert.strictEqual(await quiz.host.read(WALL + '.phase'), 'stopped');

        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        assert.strictEqual(await quiz.host.read(WALL + '.phase'), 'stopped');
        await press(quiz);
        assert.strictEqual(await quiz.host.read(WALL + '.phase'), 'waiting');
    });


    //--- Wikirace

    scenario('wikirace: mid-race the first press asks and does not end the race', async quiz => {
        await quiz.round('wikirace');
        await press(quiz);
        assert.strictEqual(await armed(quiz), false, 'no race yet');

        await quiz.host.click('wikiRacePanel.startButton');
        await until('the race to start', () => quiz.wire.some(w => w.dir === 'host→srv' && w.msg.startsWith('wr')));
        const mark = quiz.wire.length;
        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        await quiz.host.settled();
        assert.ok(!quiz.wire.has('host→srv', 'we', mark), 'the first press ended the race');
        assert.ok((await quiz.host.read('wikiRacePanel.endButton')).enabled, 'the race is still on');

        await press(quiz);
        await until('the reset to end the race', () => quiz.wire.has('host→srv', 'we', mark));
    });

    scenario('wikirace: standings in but not revealed asks; once revealed it does not', async quiz => {
        await quiz.round('wikirace');
        await quiz.host.click('wikiRacePanel.startButton');
        await quiz.host.click('wikiRacePanel.endButton');
        await until('the standings', async () => (await quiz.host.read('wikiRacePanel.revealButton')).enabled);

        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        assert.ok((await quiz.host.read('wikiRacePanel.revealButton')).enabled, 'still revealable');
        await lapse(quiz);

        await quiz.host.click('wikiRacePanel.revealButton');
        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
        assert.deepStrictEqual(await quiz.host.read('quizDisplay.wikiRaceScene.revealedOrder'), []);
    });


    //--- Music

    scenario('music: a track at the start resets at once', async quiz => {
        await quiz.round('music');
        await until('the track at the start', async () => (await MUSIC_STATUS(quiz)).includes('■ At start'));
        await press(quiz);
        assert.strictEqual(await armed(quiz), false);
    });

    scenario('music: a track part way through asks, and the first press keeps its place', async quiz => {
        await quiz.round('music');
        //The playhead is worked out rather than stored, so the probe reads it from the host's status line
        await quiz.host.click('musicPanel.playPause:');
        await until('the track to move', async () => (await MUSIC_STATUS(quiz)).includes('▶ Playing · audio · 0:01'));
        await quiz.host.click('musicPanel.playPause:');
        await until('the track to pause', async () => (await MUSIC_STATUS(quiz)).includes('❚❚ Paused'));

        await press(quiz);
        assert.strictEqual(await armed(quiz), true);
        assert.ok((await MUSIC_STATUS(quiz)).includes('❚❚ Paused'), 'the first press rewound it');

        await press(quiz);
        await until('the track back at the start', async () => (await MUSIC_STATUS(quiz)).includes('■ At start'));
    });
});

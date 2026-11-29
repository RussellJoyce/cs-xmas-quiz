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
});

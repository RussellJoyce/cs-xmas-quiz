'use strict';

//The connecting wall, whose phones keep more state than any other round's.

const assert = require('node:assert');
const { quizScenarios, until } = require('./rig');
const { WALL } = require('./fixtures');

//Picks four words. The phone sends them as the fourth goes in.
async function pick(quiz, n, words) {
    for(const word of words) await quiz.phones[n].press(quiz.phones[n].wallTile(word));
}

const status = async quiz => (await quiz.host.read('onlyConnectPanel.statusText')).value;
const statusSays = (quiz, what) => until('the host to see "' + what + '"', async () => (await status(quiz)).includes(what));

quizScenarios('only connect', { teams: 3 }, scenario => {

    scenario('nothing is on the wall until the host starts it', async quiz => {
        await quiz.round('onlyConnect');
        assert.strictEqual(await quiz.phones[1].wallTile('apple').count(), 0);
        await quiz.host.click('onlyConnectPanel.startButton');
        await until('the words', async () => (await quiz.phones[1].wallTile('apple').count()) === 1);
        await until('the same words on phone 2', async () => (await quiz.phones[2].wallTile('zinc').count()) === 1);
    });

    scenario('a wrong guess before two groups is free, and clears itself, on that phone alone', async quiz => {
        await pick(quiz, 1, ['apple', 'pear', 'red', 'blue']);
        await until('the crosses', async () => (await quiz.phones[1].wallTileCount('wallWrong')) === 4);
        assert.match(await status(quiz), /Team 1: 0 found, 3 lives/);
        assert.strictEqual(await quiz.phones[2].wallTileCount('wallWrong'), 0);
        await until('the crosses to go', async () => (await quiz.phones[1].wallTileCount('wallWrong')) === 0, 3000);
        assert.strictEqual(await quiz.phones[1].wallTile('apple').count(), 1, 'the word is back');
    });

    scenario('three groups found gives away the fourth, and finishes the team', async quiz => {
        await pick(quiz, 1, WALL.fruit);
        await statusSays(quiz, 'Team 1: 1 found, 3 lives');
        await until('four solved', async () => (await quiz.phones[1].wallTileCount('wallSolved')) === 4);
        assert.strictEqual(await quiz.phones[2].wallTileCount('wallSolved'), 0, 'only for that team');

        await pick(quiz, 1, WALL.colour);
        await until('eight solved', async () => (await quiz.phones[1].wallTileCount('wallSolved')) === 8);
        await pick(quiz, 1, WALL.metal);
        await until('the whole wall solved', async () => (await quiz.phones[1].wallTileCount('wallSolved')) === 16);
        await statusSays(quiz, 'Team 1: 4 found, 3 lives');
        assert.match(await status(quiz), /Team 1: 4 found, 3 lives, .*\(1st\)/);
    });

    scenario('stopping the wall freezes the phones still playing', async quiz => {
        const two = quiz.phones[2];
        await quiz.host.click('onlyConnectPanel.startButton');
        await until('phone 2 to freeze', async () => (await two.wallTileCount('buttonOff')) === 16);

        await two.press(two.wallTile('cat'));
        assert.strictEqual(await two.wallTileCount('multiSelected'), 0, 'a frozen tile cannot be picked');
    });

    scenario('dropped connection: what was found survives, and what was missed is caught up', async quiz => {
        await quiz.round('onlyConnect');
        await quiz.host.click('onlyConnectPanel.startButton');
        const one = quiz.phones[1];
        await until('the words', async () => (await one.wallTile('apple').count()) === 1);
        await pick(quiz, 1, WALL.pet);
        await until('four solved', async () => (await one.wallTileCount('wallSolved')) === 4);

        //The wall ends while this phone cannot hear about it
        const mark = quiz.wire.length;
        quiz.dropPhone(1);
        await quiz.host.click('onlyConnectPanel.startButton');
        assert.ok(!(await one.wallTileCount('buttonOff')), 'has not heard yet');

        await quiz.phoneBack(1, mark);
        await until('the phone to catch up with the freeze', async () => (await one.wallTileCount('buttonOff')) === 12);
        assert.strictEqual(await one.wallTileCount('wallSolved'), 4);
    });

    scenario('reload: the wall comes back with what the team found', async quiz => {
        await quiz.round('onlyConnect');
        await quiz.host.click('onlyConnectPanel.startButton');
        const two = quiz.phones[2];
        await until('the words', async () => (await two.wallTile('apple').count()) === 1);
        await pick(quiz, 2, WALL.metal);
        await until('four solved', async () => (await two.wallTileCount('wallSolved')) === 4);

        const mark = quiz.wire.length;
        await quiz.reloadPhone(2);
        await quiz.phoneBack(2, mark);
        await until('the wall back', async () => (await two.wallTileCount('wallSolved')) === 4);
        assert.strictEqual(await two.wallTile('apple').count(), 1);

        await pick(quiz, 2, WALL.pet);
        await statusSays(quiz, 'Team 2: 2 found');
        await quiz.host.click('onlyConnectPanel.startButton');
    });

    scenario('after two groups each wrong guess costs a life, and the last locks the team out', async quiz => {
        await quiz.round('onlyConnect');
        await quiz.host.click('onlyConnectPanel.startButton');
        const one = quiz.phones[1];
        await until('the words', async () => (await one.wallTile('apple').count()) === 1);
        await pick(quiz, 1, WALL.fruit);
        await until('four solved', async () => (await one.wallTileCount('wallSolved')) === 4);
        await pick(quiz, 1, ['red', 'blue', 'iron', 'tin']);
        await until('the crosses', async () => (await one.wallTileCount('wallWrong')) === 4);
        assert.match(await status(quiz), /Team 1: 1 found, 3 lives/, 'still free with one group');
        await until('the crosses to go', async () => (await one.wallTileCount('wallWrong')) === 0, 3000);

        await pick(quiz, 1, WALL.colour);
        await until('eight solved', async () => (await one.wallTileCount('wallSolved')) === 8);
        for(const lives of ['2 lives', '1 life', '0 lives']) {
            await pick(quiz, 1, ['iron', 'tin', 'cat', 'dog']);
            await statusSays(quiz, 'Team 1: 2 found, ' + lives);
            await until('the crosses to go', async () => (await one.wallTileCount('wallWrong')) === 0, 3000);
        }
        assert.match(await status(quiz), /Team 1: 2 found, 0 lives, .*\(1st\)/, 'ranked by the time to two groups');
        await until('phone 1 to freeze', async () => (await one.wallTileCount('buttonOff')) === 8);
        assert.strictEqual(await quiz.phones[2].wallTileCount('buttonOff'), 0, 'only that phone');

        //Locked out for good, even from a phone that knows the answer
        const position = word => one.frame.locator('.wallTile').evaluateAll(
            (tiles, w) => tiles.findIndex(t => t.textContent === w) + 1, word);
        const metal = await Promise.all(WALL.metal.map(position));
        await quiz.rawFrom(1, 'cg1,' + metal.join(','));
        assert.match(await status(quiz), /Team 1: 2 found, 0 lives/);

        //and after a reload
        const mark = quiz.wire.length;
        await quiz.reloadPhone(1);
        await quiz.phoneBack(1, mark);
        await until('the wall back, frozen', async () =>
            (await one.wallTileCount('wallSolved')) === 8 && (await one.wallTileCount('buttonOff')) === 8);
    });

    scenario('a team that finishes ranks above one locked out sooner, and the wall ends when all are done', async quiz => {
        //Team 1 is locked out from the last scenario. Team 2 finishes, so only team 3 is left.
        for(const group of [WALL.fruit, WALL.colour, WALL.metal]) await pick(quiz, 2, group);
        await until('phone 2 solved', async () => (await quiz.phones[2].wallTileCount('wallSolved')) === 16);
        const ranked = await status(quiz);
        assert.match(ranked, /Team 2: 4 found, 3 lives, .*\(1st\)\nTeam 1: 2 found, 0 lives, .*\(2nd\)/);
        assert.strictEqual((await quiz.host.read('onlyConnectPanel.startButton')).title, 'Stop', 'team 3 is still playing');

        await pick(quiz, 3, WALL.pet);
        await pick(quiz, 3, WALL.metal);
        for(let i = 0; i < 3; i++) {
            await pick(quiz, 3, ['apple', 'pear', 'red', 'blue']);
            await until('the crosses to go', async () => (await quiz.phones[3].wallTileCount('wallWrong')) === 0, 3000);
        }
        await until('the wall to end', async () => (await quiz.host.read('onlyConnectPanel.startButton')).title === 'Finished');
        assert.match(await status(quiz), /\(2nd\)\nTeam 3: 2 found, 0 lives, .*\(3rd\)/);
    });

    scenario('stopping the wall ranks teams on two groups by that time, and the rest not at all', async quiz => {
        await quiz.round('onlyConnect');
        await quiz.host.click('onlyConnectPanel.startButton');
        await until('the words', async () => (await quiz.phones[3].wallTile('apple').count()) === 1);
        await pick(quiz, 3, WALL.fruit);
        await pick(quiz, 3, WALL.colour);
        await statusSays(quiz, 'Team 3: 2 found');
        await pick(quiz, 1, WALL.pet);
        await statusSays(quiz, 'Team 1: 1 found');
        assert.doesNotMatch(await status(quiz), /\(1st\)/, 'no place until the wall stops');

        await quiz.host.click('onlyConnectPanel.startButton');
        const lines = (await status(quiz)).split('\n');
        assert.match(lines.find(l => l.startsWith('Team 3')), /Team 3: 2 found, 3 lives, .*\(1st\)/);
        assert.strictEqual(lines.find(l => l.startsWith('Team 1')), 'Team 1: 1 found, 3 lives');
    });
});

// node --test apple/Packages/YahuiApp/Tests/chat/quotetext.test.mjs
// Text dropped into a composer as a quote (render.js quoteText, in plain node): each line after
// `> `, an empty line as `>`, surrounding blank lines dropped, then a blank line to type after.
import test from 'node:test';
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';

const require = createRequire(import.meta.url);
globalThis.marked = require('../../Sources/ChatHost/Resources/Chat/vendor/marked.min.js');
globalThis.katex = require('../../Sources/ChatHost/Resources/Chat/vendor/katex/katex.min.js');
const R = require('../../Sources/ChatHost/Resources/Chat/render.js');

test('one line', () => {
  assert.equal(R.quoteText('hello'), '> hello\n\n');
});

test('several lines, an empty one among them, CRLF and the blank lines around', () => {
  assert.equal(R.quoteText('\n\nfirst\r\n\r\nthird  \n\n'), '> first\n>\n> third\n\n');
});

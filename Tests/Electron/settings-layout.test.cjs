const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { test } = require('node:test');
const html = readFileSync(new URL('../../electron/index.html', 'file:' + __filename),'utf8');
const js = readFileSync(new URL('../../electron/renderer.js', 'file:' + __filename),'utf8');
test('optional Slack credentials live in application settings, not destination assignment',()=>{
  const destination=html.slice(html.indexOf('id="destinationFields"'),html.indexOf('id="noteFields"'));
  assert.match(destination,/id="destinationLink"/);
  assert.match(destination,/토큰은 필요하지 않습니다/);
  assert.doesNotMatch(destination,/id="slackToken"/);
  const settings=html.slice(html.indexOf('id="slackSettingsPanel"'),html.indexOf('id="apps"'));
  assert.match(settings,/id="slackToken"/);
  assert.match(destination,/id="slackSettings"/);
});
test('global picker includes target app catalog and Slack destination editor',()=>{
  assert.match(js,/catalog\.globalAppActions/);
  assert.match(js,/destinationMode'\)\.hidden=!globalEdit\(\) && !isSlackProfile/);
  assert.match(html,/기기 설정/);
  assert.match(html,/앱 설정/);
});

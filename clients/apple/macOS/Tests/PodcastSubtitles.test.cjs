// Run offline with node --test Tests/PodcastSubtitles.test.cjs
const {test} = require('node:test')
const assert = require('node:assert/strict')
const vm = require('node:vm')
const fs = require('node:fs')
const path = require('node:path')
const context = vm.createContext({})
vm.runInContext(fs.readFileSync(path.join(__dirname,'../Sources/SparkMac/ReaderAssets/episode.js'),'utf8'),context)
const times = (raw,text) => Array.from(context.correspondingCues(context.subtitleIndex(raw),text),c=>c.time)
const phrase = 'Synthetic English sample 24.'
test('VTT BOM, cue identifiers, settings and multiline source',()=>{
  const raw='\uFEFFWEBVTT\r\n\r\nintro\r\n00:01.000 --> 00:02.000 align:start\r\n<v A>Synthetic\r\nEnglish\r\n\r\n00:02.000 --> 00:03.000\r\nsample 24.'
  assert.deepEqual(times(raw,phrase),['00:01.000','00:02.000'])
})
test('SRT with Chinese punctuation and adjacent cues',()=>{
  const raw='1\n00:00:01,000 --> 00:00:02,000\n今天一起核对\n\n2\n00:00:02,000 --> 00:00:05,000\n所有的实验记录。'
  assert.deepEqual(times(raw,'今天一起核对，所有的实验记录！'),['00:00:01,000','00:00:02,000'])
})
test('only explicitly marked TXT times are evidence',()=>{
  assert.deepEqual(times('[01:23] '+phrase,phrase),['01:23'])
  assert.deepEqual(times('01:23 '+phrase,phrase),[])
})
test('missing, untimed, ambiguous, short and paraphrased text cannot claim a match',()=>{
  for(const raw of ['',phrase,'[01:00] '+phrase+'\n[02:00] '+phrase,'[01:00] A synthetic example 24.']) {
    assert.deepEqual(times(raw,phrase),[])
  }
  assert.deepEqual(times('[01:01] Yes','Yes'),[])
  assert.deepEqual(times('[01:01] '+phrase,'Synthetic English sample 2'),[])
})
test('invalid timing, long breaks and reversed chronology fail closed',()=>{
  for(const raw of ['00:00.000 --> broken\n'+phrase,'00:02.000 --> 00:01.000\n'+phrase,
                    '[00:10] Synthetic English\n[01:20] sample 24.','[00:10] Synthetic English\n[00:01] sample 24.']) {
    assert.deepEqual(times(raw,phrase),[])
  }
})
test('VTT notes are not spoken cues and a partial decimal is not a match',()=>{
  assert.deepEqual(times('WEBVTT\n\nNOTE\n00:01.000 --> 00:02.000\n'+phrase,phrase),[])
  assert.deepEqual(times('[00:01] Synthetic English sample 24.5',phrase),[])
})
test('spoken times cannot override VTT timestamps, mixed untimed TXT stays ambiguous',()=>{
  assert.deepEqual(times('00:02.000 --> 00:06.000\n12:34 '+phrase,phrase),['00:02.000'])
  assert.deepEqual(times(phrase+'\n\n[00:02] '+phrase,phrase),[])
})

test('do not drop a negation before a Chinese quote',()=>{
  const text='支持明年全面调整公司的投资计划'
  assert.deepEqual(times('[00:01] 不'+text,text),[])
  assert.deepEqual(times('[00:01] '+text,text),['00:01'])
})
test('old linked subtitles preserve the full cue and require a unique 12-word fragment',()=>{
  const phrase='three of the big four platform companies are at or about 50% CapEx'
  const doc='**[1:45](https://example.org/t)**  \nA discussion\n\n**[1:49](https://example.org/u)**  \n'+phrase+' to sales, and so they have to go.'
  const index=context.subtitleIndex(context.legacyCaptions(doc))
  const paragraph={textContent:'This year, '+phrase+' to sales, so they have to go.'}
  const anchor=context.legacyAnchors(index,[paragraph]).get(paragraph)
  assert.equal(anchor.startTime,109)
  assert.match(anchor.text,/and so/)
  assert.equal(context.legacyAnchors(index,[paragraph, {...paragraph}]).size,0)
  assert.equal(context.legacyAnchors(index,[{textContent:'three of the big four platform companies'}]).size,0)
  const repeated=context.subtitleIndex(context.legacyCaptions(doc)+'\n[02:01] '+phrase)
  assert.equal(context.legacyAnchors(repeated,[paragraph]).size,0)
})

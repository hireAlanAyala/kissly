// Writes src/lacks_names.json: what Chromium's window has by name and
// jsdom's has not. Run by hand when jsdom's version changes
// (`node packages/pages/test/lacks_generate.mjs`). Never written by hand.
import fs from 'node:fs'
import { createRequire } from 'node:module'
import { launch } from '../../client/test/chromium.js'

// The names a window has: an interface or a namespace (a capital first),
// or a function of the window's own.
const code = `Object.getOwnPropertyNames(window).filter((name) => {
  if (name.startsWith('webkit') || name.startsWith('on') || name.startsWith('__')) return false
  let value
  try { value = window[name] } catch { return false }
  if (/^[A-Z]/.test(name)) return typeof value === 'function' || (typeof value === 'object' && value !== null)
  return typeof value === 'function'
})`
const browser = await launch()
const chromium = await browser.js(code)
await browser.close()
const { JSDOM } = createRequire(import.meta.url)('jsdom')
const window = new JSDOM('<body>', { url: 'http://localhost/', runScripts: 'dangerously' }).window
// What node gives the window in pages.mjs, and what lacks.mjs answers for.
const given = ['fetch', 'Response', 'Headers', 'Request', 'ReadableStream', 'TextDecoderStream', 'structuredClone',
  'MathMLElement', 'requestAnimationFrame', 'cancelAnimationFrame', 'crypto', 'Crypto', 'matchMedia',
  'scroll', 'scrollTo', 'scrollBy', 'TextEncoderStream', 'WritableStream', 'TransformStream',
  'ReadableStreamDefaultReader', 'ReadableStreamDefaultController', 'ByteLengthQueuingStrategy',
  'CountQueuingStrategy', 'TextEncoder', 'TextDecoder', 'URL', 'URLSearchParams', 'AbortController',
  'AbortSignal', 'queueMicrotask', 'reportError', 'atob', 'btoa']
const interfaces = chromium.filter((name) => !(name in window) && !given.includes(name)).sort()
const file = new URL('../src/lacks_names.json', import.meta.url)
fs.writeFileSync(file, JSON.stringify({
  from: `Chromium's window, by name, without what jsdom ${createRequire(import.meta.url)('jsdom/package.json').version} has`,
  interfaces,
}, null, 1) + '\n')
console.log(`${interfaces.length} names of ${chromium.length}`)
process.exit(0)

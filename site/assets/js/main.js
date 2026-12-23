const $ = selector => document.querySelector(selector)
// absent when blocked, and never awaited so it can't delay a click
const track = (name, data) => window.umami?.track(name, data)
const theme = $('#theme')
const styleSwitch = $('#style')
const browsers = ['safari','google chrome','firefox','helium']
const keys = 'sgfh'
const ids = ['safari','chrome','firefox','helium']
const demo = $('#demo')
const picker = $('#demo img')
const targets = $('#targets')
const hint = $('.stage output')

const icons = ids.map(id => {
  const icon = new Image()
  icon.src = `assets/img/browsers/${id}.webp`
  return icon
})
const easeOut = 'cubic-bezier(.23,1,.32,1)'
let resetTimer
const currentTheme = () => document.documentElement.dataset.theme
const source = name => `assets/img/${currentTheme()}/${name}.webp`
let pickerStyle = 'donut'
let selected = -1
let donutArmed = false
let listFrames = []
let donutFrames = []
let donutIdle
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')

function glide(element, x = 0, y = 5) {
  if (reducedMotion.matches) return
  element.getAnimations().forEach(animation => animation.cancel())
  element.animate([
    { opacity: 0.65, transform: `translate(${x}px, ${y}px)` },
    { opacity: 1, transform: 'none' }
  ], {duration: 170, easing: easeOut})
}

function frameFor(index) {
  if (pickerStyle === 'donut') {
    return index < 0 ? donutIdle : donutFrames[index]
  }
  return listFrames[Math.max(0, index)]
}

function highlight(index, {crossfade = true} = {}) {
  selected = index < 0 ? (pickerStyle === 'donut' ? -1 : 0) : (index + browsers.length) % browsers.length
  const next = frameFor(selected)?.src
  if (!next || picker.src === next) return
  $('#demo .previous')?.remove()
  if (crossfade && picker.naturalWidth && !reducedMotion.matches && !demo.classList.contains('opened')) {
    const previous = picker.cloneNode()
    previous.alt = ''
    previous.className = 'previous'
    picker.after(previous)
    previous.animate([{opacity: 1}, {opacity: 0}], 100).onfinish = () => previous.remove()
  }
  picker.src = next
}

function choose(index) {
  clearTimeout(resetTimer)
  donutArmed = false
  highlight(index)
  $('#destination img').src = icons[selected].src
  $('#destination strong').textContent = 'opened in ' + browsers[selected]
  demo.classList.add('opened')
  resetTimer = setTimeout(reset, 1450)
}

function reset() {
  clearTimeout(resetTimer)
  donutArmed = false
  demo.classList.remove('opened')
  if (pickerStyle === 'donut') highlight(-1, {crossfade: false})
  resetTimer = setTimeout(() => { $('#destination strong').textContent = '' }, 220)
}

function setStyle(next) {
  if (next === pickerStyle) return
  pickerStyle = next
  clearTimeout(resetTimer)
  donutArmed = false
  demo.classList.remove('opened')
  $('#destination strong').textContent = ''
  demo.dataset.style = pickerStyle
  picker.width = pickerStyle === 'donut' ? 250 : 324
  picker.height = pickerStyle === 'donut' ? 286 : 220
  hint.innerHTML = pickerStyle === 'donut'
    ? 'move toward a browser<span> or press s, g, f, h</span>'
    : 'choose a browser<span> or press s, g, f, h</span>'
  for (const button of styleSwitch.children) {
    button.setAttribute('aria-pressed', button.value === pickerStyle)
  }
  highlight(pickerStyle === 'donut' ? -1 : 0, {crossfade: false})
  glide(demo, 0, 4)
}

browsers.forEach((name, index) => {
  const button = document.createElement('button')
  button.setAttribute('aria-label', 'try ' + name)
  button.onpointerenter = () => {
    if (pickerStyle === 'list') highlight(index)
  }
  button.onfocus = () => highlight(index)
  button.onclick = () => choose(index)
  targets.append(button)
})

demo.onpointermove = e => {
  if (pickerStyle !== 'donut' || e.pointerType === 'touch' || demo.classList.contains('opened')) return
  const rect = demo.getBoundingClientRect()
  const radius = rect.width / 2
  const dx = (e.clientX - (rect.left + radius)) / radius
  const dy = (rect.top + radius - e.clientY) / radius
  const dist = Math.hypot(dx, dy)
  let angle = Math.atan2(dx, dy) + Math.PI / 4
  if (angle < 0) angle += Math.PI * 2
  const zone = Math.floor(angle / (Math.PI / 2)) % 4
  if (dist < 0.472) {
    donutArmed = true
    highlight(dist >= 0.096 ? zone : -1)
  } else if (dist <= 1) {
    highlight(zone)
  } else if (donutArmed) {
    choose(zone)
  } else {
    highlight(-1)
  }
}

demo.onpointerleave = () => {
  if (pickerStyle !== 'donut' || demo.classList.contains('opened')) return
  if (donutArmed && selected >= 0) {
    choose(selected)
    return
  }
  donutArmed = false
  highlight(-1)
}

demo.onclick = e => {
  if (e.target === picker && demo.classList.contains('opened')) reset()
}

for (const button of styleSwitch.children) {
  button.onclick = () => setStyle(button.value)
}

document.addEventListener('keydown', e => {
  if ($('dialog').open || e.altKey || e.ctrlKey || e.metaKey || e.target.matches('input')) return
  if (demo.getBoundingClientRect().bottom < 70) return
  if (e.key === 'Escape') return reset()
  const hotkey = keys.indexOf(e.key.toLowerCase())
  if (hotkey >= 0) return choose(hotkey)
  if (pickerStyle === 'donut' && e.key === 'Enter' && selected >= 0 && !e.target.closest('a,button')) {
    e.preventDefault()
    return choose(selected)
  }
  if (targets.contains(e.target) && ['ArrowUp','ArrowDown','ArrowLeft','ArrowRight'].includes(e.key)) {
    const current = selected
    if (demo.classList.contains('opened')) reset()
    e.preventDefault()
    const step = (e.key === 'ArrowUp' || e.key === 'ArrowLeft') ? -1 : 1
    const next = current < 0 ? (step > 0 ? 0 : browsers.length - 1) : (current + step + browsers.length) % browsers.length
    highlight(next)
    targets.children[selected].focus({preventScroll: true})
  }
})

const settings = [...document.querySelectorAll('.tab')]
let slide = 0
function showSlide(index) {
  slide = (index + settings.length) % settings.length
  const file = 'settings-' + settings[slide].dataset.screen
  const name = settings[slide].firstChild.textContent
  const img = $('.screen img')
  if (img.getAttribute('src') !== source(file)) {
    img.src = source(file)
    img.onload = () => glide(img, 0, 0)
  }
  img.alt = 'browserer settings, ' + name
  $('.controls span').textContent = name + ' · ' + (slide + 1) + '/' + settings.length
  settings.forEach((button, i) => {
    button.setAttribute('aria-expanded', i === slide)
    button.nextElementSibling.setAttribute('aria-hidden', i !== slide)
    button.querySelector('span').textContent = i === slide ? '−' : '+'
    button.onclick = () => showSlide(i)
  })
}
function bindGallery() {
  $('.controls button').onclick = () => showSlide(slide - 1)
  $('.controls button:last-child').onclick = () => showSlide(slide + 1)
  $('.gallery').onkeydown = e => {
    if (e.key === 'ArrowLeft') showSlide(slide - 1)
    if (e.key === 'ArrowRight') showSlide(slide + 1)
  }
  let start
  $('.screen').ontouchstart = e => start = e.touches[0].clientX
  $('.screen').ontouchend = e => {
    const dx = e.changedTouches[0].clientX - start
    if (Math.abs(dx) > 45) showSlide(slide + (dx < 0 ? 1 : -1))
  }
  $('.screen').onclick = () => {
    $('dialog img').src = $('.screen img').src
    $('dialog img').alt = $('.screen img').alt
    $('dialog').showModal()
  }
}
$('dialog').onclick = event => {
  if (event.target === $('dialog') || event.target.closest('button')) $('dialog').close()
}

const examples = [
  ['newsletter', 'clean url', 'example.com/read?id=42', '&utm_source=email&fbclid=abc',
    'example.com/read?id=42', 'keep the article id and remove the tags that identify the email campaign.'],
  ['short link', 'github', 't.co/abc123', '',
    'github.com/hesennivas/browserer', 'the picker expands the short link so you can check the github destination before opening it.'],
  ['google docs', 'work profile', 'docs.google.com/document/d/report', '',
    'google chrome · work', 'a rule for docs.google.com opens this report in your work profile. hold option when clicking to choose a different profile.'],
  ['meeting invite', 'zoom', 'zoom.us/j/123456789', '',
    'zoom', 'with app handoff enabled, the meeting opens directly in zoom when it’s installed.'],
  ['lookalike url', 'real domain', 'http://github.com.example.org/login', '',
    'example.org', 'the actual domain is example.org. the picker highlights it and flags the unencrypted http connection.']
]
function showExample(index) {
  const [,,url,tracking,result,description] = examples[index]
  const buttons = [...document.querySelectorAll('#examples button')]
  if (buttons[index].getAttribute('aria-pressed') === 'true') return
  const oldPositions = buttons.map(button => button.getBoundingClientRect().top)
  for (const button of buttons) {
    button.getAnimations().filter(animation => animation.id === 'reorder').forEach(animation => animation.cancel())
  }
  const code = $('#example code')
  code.textContent = url
  if (tracking) {
    const tags = document.createElement('del')
    tags.textContent = tracking
    code.append(tags)
  }
  $('#example strong').textContent = result
  $('#example p').textContent = description
  $('#example').style.order = index * 2 + 1
  glide($('#example > div'))
  buttons.forEach((button, i) => {
    button.setAttribute('aria-pressed', i === index)
  })
  buttons.forEach((button, i) => {
    const shift = oldPositions[i] - button.getBoundingClientRect().top
    if (shift && !reducedMotion.matches) {
      button.animate([{transform: `translateY(${shift}px)`}, {transform: 'none'}],
        {id: 'reorder', duration: 180, easing: easeOut})
    }
  })
}
examples.forEach(([from, to], i) => {
  const button = document.createElement('button')
  button.innerHTML = `<span>${from}</span><span aria-hidden="true">→</span><span>${to}</span>`
  button.style.order = i * 2
  button.setAttribute('aria-controls', 'example')
  button.onclick = () => showExample(i)
  $('#examples').append(button)
})
showExample(2)

function applyTheme() {
  for (const button of theme.children) button.setAttribute('aria-pressed', button.value === currentTheme())
  listFrames = ids.map(id => {
    const frame = new Image()
    frame.src = source('picker-' + id)
    return frame
  })
  donutFrames = ids.map(id => {
    const frame = new Image()
    frame.src = source('donut-' + id)
    return frame
  })
  donutIdle = new Image()
  donutIdle.src = source('donut-idle')
  highlight(selected, {crossfade: false})
  showSlide(slide)
}
let copyTimer
$('#copy').onclick = async () => {
  const label = $('#copy span')
  const command = $('#install code')
  track('copy-brew')
  try {
    await navigator.clipboard.writeText(command.textContent)
    label.textContent = 'copied'
  } catch {
    window.getSelection().selectAllChildren(command)
    label.textContent = 'selected'
  }
  clearTimeout(copyTimer)
  copyTimer = setTimeout(() => { label.textContent = 'copy' }, 2000)
}
bindGallery()
let sendTimer
for (const button of document.querySelectorAll('.send')) {
  button.dataset.label = button.textContent
  button.onclick = async () => {
    track('send-to-mac')
    const url = location.origin + location.pathname
    if (navigator.share) {
      try {
        await navigator.share({title: 'browserer', text: 'choose where each link opens on your mac.', url})
        return
      } catch (error) {
        if (error.name === 'AbortError') return
      }
    }
    try {
      await navigator.clipboard.writeText(url)
      button.textContent = 'link copied'
    } catch {
      button.textContent = url
    }
    clearTimeout(sendTimer)
    sendTimer = setTimeout(() => {
      for (const send of document.querySelectorAll('.send')) send.textContent = send.dataset.label
    }, 2000)
  }
}
for (const button of theme.children) {
  button.onclick = () => {
    if (button.value === currentTheme()) return
    document.documentElement.dataset.theme = button.value
    applyTheme()
    try { localStorage.setItem('browserer.theme', button.value) } catch {}
    // a changed url counts as a page view, so only drop a theme that would override the saved one
    const url = new URL(location.href)
    url.searchParams.delete('theme')
    history.replaceState(null, '', url)
  }
}
document.addEventListener('click', event => {
  const link = event.target.closest('a[href^="https://github.com/hesennivas/browserer"]')
  if (!link) return
  const area = link.closest('header, footer, .hero, #install')
  track(link.href.endsWith('.dmg') ? 'download' : 'github', {place: area.id || area.className || area.localName})
})
applyTheme()

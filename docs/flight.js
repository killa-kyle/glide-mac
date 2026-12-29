for (const button of document.querySelectorAll('[data-copy]')) {
  const prompt = document.getElementById(button.dataset.copy)
  const status = button.nextElementSibling
  button.hidden = false
  button.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(prompt.textContent.trim())
      status.textContent = 'Copied. Paste it into your agent.'
    } catch {
      const range = document.createRange()
      range.selectNodeContents(prompt)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      status.textContent = 'Text selected. Use Copy on your device.'
    }
  })
}
function revealSection() {
  const target = document.getElementById(location.hash.slice(1))
  if (target instanceof HTMLDetailsElement) target.open = true
}
revealSection()
window.addEventListener('hashchange', revealSection)

const hero = document.querySelector('.hero')
const glider = document.querySelector('.glider')
const player = document.querySelector('dialog')
const film = player.querySelector('video')
const reduced = matchMedia('(prefers-reduced-motion: reduce)')
const bar = glider.querySelector('.bar')
const motion = hero.querySelector('.motion')
const intro = hero.querySelector('.intro')
const stacked = matchMedia('(max-width:760px)')
const clamp = (value, min, max) => Math.max(min, Math.min(value, max))
let drag, frame, cursor, bounds, sky
let moved = false, paused = false, keyboard = false, visible = true, hovering = false
let x = 0, y = 0, vx = 0, vy = 0, angle = 0, spin = 0
let time = 0, last = 0

function measure() {
  const half = glider.offsetWidth / 2
  const cx = glider.offsetLeft
  const top = glider.offsetTop
  bounds = {
    left: half + 12 - cx, right: hero.clientWidth - cx - half - 12,
    up: hero.querySelector('header').offsetHeight - top,
    down: hero.clientHeight - top - glider.offsetHeight - 12
  }
  // Reserve the actual text width so that steering can't cover a link.
  const text = document.createRange()
  let edge = 0
  for (const line of intro.children) {
    text.selectNodeContents(line)
    edge = Math.max(edge, ...Array.from(text.getClientRects(), rect => rect.right))
  }
  sky = {
    left: stacked.matches ? bounds.left + 8 : edge + half + 24 - cx,
    right: bounds.right - 10,
    up: stacked.matches ? intro.offsetTop + intro.offsetHeight - top + 4 : bounds.up + 10,
    down: bounds.down - (stacked.matches ? 48 : 12)
  }
  cursor = null
  place(0, 0)
  resume()
}
function render() {
  glider.style.transform = `translate(calc(-50% + ${x}px),${y}px) rotate(${angle}rad)`
  bar.style.transform = `rotate(${-angle * .72}rad)`
}
function place(toX, toY) {
  vx = vy = angle = spin = 0
  x = clamp(toX, bounds.left, bounds.right)
  y = clamp(toY, bounds.up, bounds.down)
  render()
}
function resume() {
  if (frame || !visible || document.hidden || paused || reduced.matches ||
      keyboard || drag || player.open || hovering) return
  last = performance.now()
  frame = requestAnimationFrame(fly)
}
function stop() {
  cancelAnimationFrame(frame)
  frame = null
}
function fly(now) {
  const dt = clamp((now - last) / 1000, 0, .05)
  last = now
  time += dt
  // A broad traverse with shorter updrafts. Different periods keep turns
  // from always happening at the same altitude.
  const across = .5 + .41 * Math.sin(time * .55) + .08 * Math.sin(time * 1.27)
  const lift = .5 - .34 * Math.sin(time * .78) - .13 * Math.sin(time * 1.61)
  let tx = sky.left + across * (sky.right - sky.left)
  let ty = sky.up + lift * (sky.down - sky.up)
  if (cursor) {
    const pull = .82 * Math.exp(-Math.max(0, now - cursor.at - 600) / 950)
    tx += (clamp(cursor.x, sky.left, sky.right) - tx) * pull
    ty += (clamp(cursor.y, sky.up, sky.down) - ty) * pull
  }
  // Integrate damped steering in seconds. The suspended bar lags turns
  // under lateral acceleration and swings back under gravity.
  const ax = clamp(8 * (tx - x) - 5 * vx, -600, 600)
  const ay = clamp(7 * (ty - y) - 4.8 * vy, -520, 520)
  vx = clamp(vx + ax * dt, -250, 250)
  vy = clamp(vy + ay * dt, -190, 190)
  x += vx * dt
  y += vy * dt
  spin += (ax / 48 - 23 * Math.sin(angle) - 4.5 * spin) * dt
  angle = clamp(angle + spin * dt, -.19, .19)
  render()
  frame = requestAnimationFrame(fly)
}
hero.addEventListener('pointermove', event => {
  if (event.pointerType !== 'mouse' || drag || reduced.matches) return
  const rect = hero.getBoundingClientRect()
  cursor = {x: event.clientX - rect.left - glider.offsetLeft,
    y: event.clientY - rect.top - glider.offsetTop - glider.offsetHeight / 2,
    at: performance.now()}
})
hero.addEventListener('pointerleave', () => { cursor = null })
glider.addEventListener('pointerleave', () => { hovering = false; resume() })
glider.addEventListener('pointerdown', event => {
  if (!event.isPrimary || event.button !== 0) return
  stop()
  keyboard = moved = false
  drag = {id: event.pointerId, startX: event.clientX, startY: event.clientY, x, y}
  glider.setPointerCapture(event.pointerId)
})
glider.addEventListener('pointermove', event => {
  // Keep the play target steady only when the mouse moves over it.
  if (event.pointerType === 'mouse' && !drag) { hovering = true; stop() }
  if (event.pointerId !== drag?.id) return
  const dx = event.clientX - drag.startX
  const dy = event.clientY - drag.startY
  if (!moved && Math.hypot(dx, dy) < 6) return
  moved = true
  place(drag.x + dx, drag.y + dy)
})
glider.addEventListener('lostpointercapture', () => { drag = null; resume() })
glider.addEventListener('focus', () => {
  if (glider.matches(':focus-visible')) { keyboard = true; stop() }
})
glider.addEventListener('blur', () => { keyboard = false; resume() })
glider.addEventListener('keydown', event => {
  const step = {ArrowLeft: [-32, 0], ArrowRight: [32, 0], ArrowUp: [0, -32], ArrowDown: [0, 32]}[event.key]
  if (!step && event.key !== 'Escape') return
  event.preventDefault()
  keyboard = true
  stop()
  if (step) place(x + step[0], y + step[1])
  else place(0, 0)
})
motion.addEventListener('click', () => {
  paused = !paused
  motion.classList.toggle('paused', paused)
  motion.title = paused ? 'Resume flight' : 'Pause flight'
  motion.setAttribute('aria-label', motion.title)
  if (paused) stop()
  else resume()
})
function preference() {
  motion.hidden = reduced.matches
  stop()
  measure()
}
reduced.addEventListener('change', preference)
window.addEventListener('resize', measure)
document.fonts.ready.then(measure)
document.addEventListener('visibilitychange', () => document.hidden ? stop() : resume())
new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting
  if (visible) resume()
  else stop()
}).observe(hero)
preference()

for (const link of [glider, ...document.querySelectorAll('.chapters a')]) {
  link.addEventListener('click', event => {
    if (link === glider && moved && event.detail) {
      event.preventDefault()
      moved = false
      return
    }
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || !player.showModal) return
    event.preventDefault()
    stop()
    film.poster = link.dataset.poster || 'print-quotes.jpg'
    player.querySelector('a').href = link.href
    player.showModal()
    film.currentTime = Number(link.hash.slice(3))
    film.play().catch(() => { if (film.error) player.querySelector('p').hidden = false })
  })
}
film.addEventListener('error', () => { player.querySelector('p').hidden = false })
player.addEventListener('click', event => {
  if (event.target === player) player.close()
})
player.addEventListener('close', () => { film.pause(); resume() })

// A repeated link to a manually closed answer does not fire hashchange.
document.querySelector('a[href="#own-model"]').addEventListener('click', reveal => {
  document.getElementById(reveal.currentTarget.hash.slice(1)).open = true
})

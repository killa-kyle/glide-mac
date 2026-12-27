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
let drag, frame, moved = false
let x = 0, y = 0, targetX = 0, targetY = 0

function draw() {
  const dx = targetX - x
  const dy = targetY - y
  const settled = reduced.matches || Math.hypot(dx, dy) < .25
  x = settled ? targetX : x + dx * .18
  y = settled ? targetY : y + dy * .18
  const bank = settled ? 0 : Math.max(-7, Math.min(7, dx * .18))
  glider.style.transform = 'translate(calc(-50% + ' + x + 'px),' + y + 'px) rotate(' + bank + 'deg)'
  frame = settled ? null : requestAnimationFrame(draw)
}
function fly(toX, toY) {
  const half = glider.offsetWidth / 2
  const left = glider.offsetLeft - half
  const top = glider.offsetTop
  targetX = Math.max(12 - left, Math.min(toX, hero.clientWidth - left - 2 * half - 12))
  targetY = Math.max(hero.querySelector('header').offsetHeight - top,
    Math.min(toY, hero.clientHeight - top - glider.offsetHeight - 12))
  if (!frame) frame = requestAnimationFrame(draw)
}
glider.addEventListener('pointerdown', event => {
  if (!event.isPrimary || event.button !== 0) return
  moved = false
  drag = {id: event.pointerId, startX: event.clientX, startY: event.clientY, x, y}
  glider.setPointerCapture(event.pointerId)
})
glider.addEventListener('pointermove', event => {
  if (event.pointerId !== drag?.id) return
  const dx = event.clientX - drag.startX
  const dy = event.clientY - drag.startY
  if (!moved && Math.hypot(dx, dy) < 6) return
  moved = true
  fly(drag.x + dx, drag.y + dy)
})
glider.addEventListener('lostpointercapture', () => { drag = null })
glider.addEventListener('keydown', event => {
  const step = {ArrowLeft: [-32, 0], ArrowRight: [32, 0], ArrowUp: [0, -32], ArrowDown: [0, 32]}[event.key]
  if (step) {
    event.preventDefault()
    fly(targetX + step[0], targetY + step[1])
  }
  if (event.key === 'Escape') fly(0, 0)
})
window.addEventListener('resize', () => fly(0, 0))

for (const link of [glider, ...document.querySelectorAll('.chapters a')]) {
  link.addEventListener('click', event => {
    if (link === glider && moved && event.detail) {
      event.preventDefault()
      moved = false
      return
    }
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || !player.showModal) return
    event.preventDefault()
    player.showModal()
    film.currentTime = Number(link.hash.slice(3))
    film.play().catch(error => {
      if (error.name === 'NotSupportedError') location.assign(link.href)
    })
  })
}
player.addEventListener('click', event => {
  if (event.target === player) player.close()
})
player.addEventListener('close', () => film.pause())

// A repeated link to a manually closed answer does not fire hashchange.
document.querySelector('a[href="#own-model"]').addEventListener('click', reveal => {
  document.getElementById(reveal.currentTarget.hash.slice(1)).open = true
})

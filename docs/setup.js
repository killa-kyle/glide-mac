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
document.querySelector('a[href="#own-model"]').addEventListener('click', () => {
  document.getElementById('own-model').open = true
})

const play = document.querySelector('.demo a')
const film = document.querySelector('video')
play.addEventListener('click', event => {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
  event.preventDefault()
  play.hidden = true
  film.hidden = false
  film.focus({ preventScroll: true })
  film.play().catch(error => {
    if (error.name === 'NotSupportedError') location.assign(play.href)
  })
})

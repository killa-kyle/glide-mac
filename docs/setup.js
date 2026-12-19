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
if (location.hash === '#own-model') document.getElementById('own-model').open = true
document.querySelector('a[href="#own-model"]').addEventListener('click', () => {
  document.getElementById('own-model').open = true
})

const actions = [
  ['Open "Receipt"', 'AXButton', 'Press Receipt to open the bill for job 084.', 'receipt'],
  ['Read "Total"', 'AXStaticText', 'Match Total, skip Subtotal and hold $52.91 in memory.', 'total'],
  ['Open "Job log"', 'AXButton', 'Show the project log in the same window.', 'log'],
  ['Fill "Render cost"', 'AXTextField', 'Check the field is empty, write $52.91 and read it back.', 'cost'],
  ['Open "Receipt"', 'AXButton', 'Go back to the same receipt for the time billed.', 'receipt'],
  ['Read "GPU hours"', 'AXStaticText', 'Read 6.5 from the line labeled GPU hours.', 'hours'],
  ['Open "Job log"', 'AXButton', 'Return to the log. The cost is already filled in.', 'log'],
  ['Fill "Hours used"', 'AXTextField', 'Write 6.5 into the empty field and verify the value.', 'used'],
  ['Check "Logged"', 'AXCheckBox', 'Press the unchecked box and verify it changed. Nothing is submitted.', 'logged']
]
const play = one('#play')
const scrub = one('#scrub')
let step = 0
let timer
function paint(n) {
  step = n
  scrub.value = n
  const a = actions[n-1]
  one('#count').textContent = '0'+n+' / 09'
  one('#command').textContent = a ? a[0] : 'Review the job'
  one('#explain').textContent = a ? a[2] : 'Copy the cost and GPU hours from a render receipt into the job log. Mark it logged when both fields match.'
  one('#ax').textContent = a ? 'AXWindow → '+a[1] : 'Target → Glide Practice'
  const log = [3,4,7,8,9].includes(n)
  one('#bill').hidden = log
  one('#board').hidden = !log
  one('#log').classList.toggle('selected',log)
  one('#receipt').classList.toggle('selected',!log)
  one('#cost b').textContent = n>=4 ? '$52.91' : '—'
  one('#used b').textContent = n>=8 ? '6.5' : '—'
  one('#logged').textContent = n===9 ? '☑  Logged' : '☐  Logged'
  document.querySelectorAll('.focus').forEach(el=>el.classList.remove('focus'))
  if(a) one('#'+a[3]).classList.add('focus')
  one('#prev').disabled = !n
  one('#forward').disabled = n===9
  play.textContent = timer ? 'Pause' : n===9 ? 'Replay' : n ? 'Continue' : 'Play preview'
}
function manual(n) {
  clearInterval(timer)
  timer = null
  paint(n)
}
play.onclick = ()=>{
  if(timer) return manual(step)
  timer = setInterval(()=>step===8 ? manual(9) : paint(step+1),4000)
  paint(step===9 || !step ? 1 : step)
}
one('#prev').onclick = ()=>manual(step-1)
one('#forward').onclick = ()=>manual(step+1)
scrub.oninput = ()=>manual(+scrub.value)
paint(0)

const paths = [
  ['No model setup or fees', 'Pick an app and type steps, or choose Try sample. Review the steps and press Run steps.', 'No model request. Glide reads controls, makes changes and checks fields on your Mac.'],
  ['Use your local model', 'Start Ollama or LM Studio and load a model. In Glide choose Connect a model → Local server. Pick your server, enter the model ID and select Draft locally.', 'Glide sends the text you type, command rules, model ID and any key to 127.0.0.1. Check whether your server logs or forwards requests.'],
  ['Use your API key', 'In Glide choose Connect a model → Hosted provider. Pick OpenAI, OpenRouter or Other HTTPS. Enter the model ID and key in the app. Check the destination, then select Send to provider.', 'Your provider gets your typed request, command rules, model ID and key. It may retain requests and charge you. Glide clears the key when you close the sheet.']
]
document.querySelectorAll('[data-mode]').forEach((button,i)=>button.onclick=()=>{
  document.querySelectorAll('[data-mode]').forEach(b=>b.setAttribute('aria-pressed',String(b===button)))
  ;['modeTitle','setup','outgoing'].forEach((id,j)=>one('#'+id).textContent=paths[i][j])
  one('#review').hidden = !i
})

const draft = one('#draft')
const simulate = one('#simulate')
one('#repo').onclick = ()=>{
  draft.disabled = false
  simulate.disabled = true
  one('#message').textContent = 'Ready to copy the public GitHub URL.'
  one('#delivery').textContent = 'Copy replaces your clipboard. It may sync between devices.'
}
draft.onclick = async ()=>{
  const url = one('#repo').href
  try {
    await navigator.clipboard.writeText(url)
    one('#delivery').textContent = 'Copied. Your email is a preview on this page.'
  } catch {
    one('#delivery').textContent = 'Clipboard unavailable. Select the link in the preview to copy it manually.'
  }
  one('#message').textContent = 'Thought you might like this.\n\n'+url
  simulate.disabled = false
}
simulate.onclick = ()=>{
  one('#delivery').textContent = 'Simulation complete. No email was sent.'
  simulate.disabled = true
}

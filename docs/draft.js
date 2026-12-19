document.querySelector('form').addEventListener('submit',event=>{
  event.preventDefault()
  const read = id=>encodeURIComponent(document.getElementById(id).value)
  location.href='mailto:'+read('recipient').replace('%40','@')+'?subject='+read('subject')+'&body='+read('message')
})

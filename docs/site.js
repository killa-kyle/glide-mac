const one = s => document.querySelector(s)
const video = one("#demo video")
const steps = [...document.querySelectorAll('[data-time]')]
const trace = [
  ['AXWindow → AXLink','Three dated links. November 19 was the newest.'],
  ['AXWindow → AXStaticText','Glide read the sample total of $52.91 and skipped the subtotal.'],
  ['AXWindow → Tab','One tab matched “Lab notes”. Glide switched to it.'],
  ['AXWindow → AXTextArea','Glide read the field back. It contained the sample total of $52.91.']
]
function show(i) {
  steps.forEach((b,k)=>b.setAttribute('aria-pressed',String(k===i)))
  one('#role').textContent=trace[i][0]
  one('#detail').textContent=trace[i][1]
}
show(3)
steps.forEach((button,i)=>button.onclick=()=>{
  video.pause()
  video.currentTime=Number(button.dataset.time)
  show(i)
})
video.ontimeupdate=()=>{if(!video.paused)show(video.currentTime<2.48?0:video.currentTime<3?1:video.currentTime<3.8?2:3)}
one('.copy').onclick=async e=>{
  try {await navigator.clipboard.writeText(one('pre code').textContent);e.target.textContent='Copied'}
  catch {window.getSelection().selectAllChildren(one('pre code'));e.target.textContent='Select and copy'}
}
fetch('results.json?v=50').then(r=>r.json()).then(data=>{
  const median=a=>{let v=a.filter(Number.isFinite).sort((a,b)=>a-b);return (v[Math.floor(v.length/2)]+v[Math.floor((v.length-1)/2)])/2000}
  const max=Math.max(...data.trials.flatMap(t=>[median(t.glide),median(t.skydive)]))
  for(const t of data.trials){
    const row=document.createElement('div')
    row.className='metric'
    const heading=document.createElement('h3')
    heading.textContent=t.name
    row.append(heading)
    for(const key of ['glide','skydive']){
      const v=median(t[key])
      const bar=document.createElement('div')
      bar.innerHTML='<span>'+key[0].toUpperCase()+key.slice(1)+' · '+t[key].filter(Number.isFinite).length+'/5</span><em style="width:'+100*v/max+'%"></em><strong>'+v.toFixed(2)+' s</strong>'
      row.append(bar)
    }
    one('#bars').append(row)
  }
  one('#sample').textContent=data.note
}).catch(()=>{one('#sample').textContent='Open the individual runs for the full data.'})

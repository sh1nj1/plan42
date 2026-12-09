import { applyPptFormatting } from '../ppt_formatting'
import { renderPptChart } from '../ppt_chart'

function slide(data = {}) {
  document.body.innerHTML = '<div class="ppt-slide" data-ppt-width="12192000" data-ppt-height="6858000"><div class="ppt-slide-element"><p></p></div></div>'
  const root = document.querySelector('.ppt-slide')
  root.dataset.pptFormat = JSON.stringify({ fill: '#222222' })
  const element = root.firstElementChild
  element.dataset.pptFormat = JSON.stringify(data)
  return { root, element }
}

test('restores bounded coordinates, typography and shapes inside the slide', () => {
  const { root, element } = slide({ x:-10, y:12, w:110, h:35, fill:'#fedf00', color:'#ffffff', fontSize:2.5, font:'Malgun Gothic', lineHeight:1.2, spaceAfter:1, align:'ctr', shape:'ellipse', stroke:'#222222', strokeWidth:0.1, anchor:'ctr', insets:[1,2,3,4] })
  applyPptFormatting()
  expect(root.classList.contains('ppt-slide--precise')).toBe(true)
  expect(root.style.aspectRatio).toBe('12192000 / 6858000')
  expect(root.style.getPropertyValue('--ppt-ratio')).toBe('12192000 / 6858000')
  expect(element.style.position).toBe('absolute')
  expect(element.style.left).toBe('-10%')
  expect(element.style.width).toBe('110%')
  expect(element.style.fontSize).toBe('2.5cqw')
  expect(element.style.color).toBe('rgb(255, 255, 255)')
  expect(element.style.fontFamily).toContain('Apple SD Gothic Neo')
  expect(element.style.marginBottom).toBe('1cqw')
  expect(element.style.borderRadius).toBe('50%')
  expect(element.style.padding).toBe('2cqw 3cqw 4cqw 1cqw')
  expect(element.style.justifyContent).toBe('center')
  element.dataset.pptFormat = JSON.stringify({shape:'roundRect'})
  applyPptFormatting(element)
  expect(element.style.borderRadius).toBe('0.7cqw')
})

test('ignores malformed data and CSS or out-of-bounds payloads', () => {
  const { root, element } = slide({ x:'0;position:fixed', y:1e9, w:-1, h:Infinity, fill:'url(https://invalid)', color:'expression(x)', fontSize:1e8, font:'__proto__', align:'toString', anchor:'constructor', insets:[1,-1,2,3], position:'fixed' })
  applyPptFormatting(root)
  expect(element.getAttribute('style')).toBeNull()
  for(const value of ['oops','null','[]','0']) {
    element.dataset.pptFormat=value
    applyPptFormatting(root)
    expect(element.getAttribute('style')).toBeNull()
  }
  root.removeAttribute('data-ppt-format')
  applyPptFormatting()
})

test('renders positioned elements when slide-level formatting is absent', () => {
  const { root, element } = slide({ x: 5, y: 12, w: 80, h: 35 })
  root.removeAttribute('data-ppt-format')

  applyPptFormatting(root)

  expect(root.classList.contains('ppt-slide--precise')).toBe(true)
  expect(root.style.aspectRatio).toBe('12192000 / 6858000')
  expect(root.hasAttribute('data-ppt-format')).toBe(false)
  expect(element.style.position).toBe('absolute')
  expect(element.style.left).toBe('5%')
})

test.each([
  '{"fontSize":2}',
  'invalid',
  '{"x":5,"y":12,"w":80}',
  '{"x":5,"y":12,"w":-80,"h":35}',
  '{"x":5,"y":12,"w":80,"h":35}',
])('keeps ordinary slide layout without a positioned slide element (%s)', format => {
  const { root, element } = slide()
  root.removeAttribute('data-ppt-format')
  const paragraph = element.firstElementChild
  paragraph.dataset.pptFormat = '{"x":5,"y":12,"w":80,"h":35}'
  element.dataset.pptFormat = format
  if (format === paragraph.dataset.pptFormat) element.classList.remove('ppt-slide-element')

  applyPptFormatting(root)

  expect(root.classList.contains('ppt-slide--precise')).toBe(false)
  expect(element.getAttribute('style')).toBeNull()
})

test('formats streamed descendants and turbo-loaded slides', async () => {
  const { root, element } = slide({fontSize:2})
  await new Promise(resolve=>setTimeout(resolve,0))
  expect(element.style.fontSize).toBe('2cqw')
  element.dataset.pptFormat = JSON.stringify({fontSize:3})
  document.dispatchEvent(new window.Event('turbo:load'))
  expect(element.style.fontSize).toBe('3cqw')
  root.dataset.pptWidth='invalid'
  applyPptFormatting(root)
})

function chartElement() {
  const element=document.createElement('div')
  element.className='ppt-slide-chart'
  element.innerHTML='<table><tbody><tr><td>Source data</td></tr></tbody></table>'
  return element
}

test('renders sparse line charts without shifting labels or joining across missing values', () => {
  const element=chartElement()
  const chart={min:0,max:20,series:[['PHQ',{'0':'1주','2':'3주','10':'<script>bad</script>'},{'0':'16','1':'','2':'15','10':'6'}]]}
  renderPptChart(element,chart)
  expect(element.querySelectorAll('circle')).toHaveLength(3)
  expect(element.querySelectorAll('script')).toHaveLength(0)
  expect(element.querySelector('svg').textContent).toContain('<script>bad</script>')
  expect(element.querySelector('path').getAttribute('d').match(/M/g)).toHaveLength(2)
  expect(element.querySelector('table').textContent).toBe('Source data')
  renderPptChart(element,chart)
  expect(element.querySelectorAll('svg')).toHaveLength(1)
  renderPptChart(element,{series:[['Changed',{'0':'A'},{'0':'1'}]]})
  expect(element.querySelectorAll('svg')).toHaveLength(1)
})

test('rejects invalid and oversized chart data without replacing the source table', () => {
  for(const data of [null,{}, {series:Array(21).fill([])}, {series:[null]}, {series:[['x',{},{}]]}, {series:[['x',{'0':'A'},{'0':'NaN'}]]}, {min:20,max:0,series:[['x',{'0':'A'},{'0':'2'}]]}, {series:[['x',{},Object.fromEntries(Array.from({length:1001},(_,i)=>[i,1]))]]}]) {
    const element=chartElement()
    renderPptChart(element,data)
    expect(element.querySelector('svg')).toBeNull()
  }
})

test('formats chart data embedded in a sanitized slide', () => {
  const { element }=slide({chart:{series:[['Data',{'0':'A'},{'0':'3'}]]}})
  element.classList.add('ppt-slide-chart')
  applyPptFormatting()
  expect(element.querySelectorAll('svg')).toHaveLength(1)
})

test('applies bounded orientation and inherited paragraph spacing', () => {
  const {root, element} = slide({rotation:90, flipH:true, flipV:false, spaceBefore:2, spaceAfterEm:0.5, lineHeightPoints:2.5})
  applyPptFormatting(root)
  expect(element.style.transform).toBe('rotate(90deg) scaleX(-1) scaleY(1)')
  expect(element.style.transformOrigin).toBe('center center')
  expect(element.style.marginTop).toBe('2cqw')
  expect(element.style.marginBottom).toBe('0.5em')
  expect(element.style.lineHeight).toBe('2.5cqw')
  element.dataset.pptFormat = JSON.stringify({rotation:270, flipH:false, flipV:true, spaceBeforeEm:1})
  applyPptFormatting(root)
  expect(element.style.transform).toBe('rotate(270deg) scaleX(1) scaleY(-1)')
  expect(element.style.marginTop).toBe('1em')
})

test('rejects orientation and spacing injection or invalid types', () => {
  const {root, element} = slide({rotation:'90deg);background:red', flipH:'true', flipV:1, spaceBefore:-1, spaceAfterEm:'2', lineHeightPoints:1000})
  applyPptFormatting(root)
  expect(element.getAttribute('style')).toBeNull()
})

test('applies authored table proportions idempotently and rejects unsafe dimensions', () => {
  const { root, element } = slide()
  element.innerHTML = '<table class="ppt-slide-table"><tbody><tr><td>A</td><td>B</td></tr><tr><td colspan="2">C</td></tr></tbody></table>'
  const table = element.firstElementChild
  table.dataset.pptFormat = JSON.stringify({ columns: [25,75], rows: [20,80] })
  applyPptFormatting(root)
  applyPptFormatting(root)
  expect([...table.querySelectorAll('col')].map(col => col.style.width)).toEqual(['25%', '75%'])
  expect([...table.rows].map(row => row.style.height)).toEqual(['20%', '80%'])
  for (const invalid of [[], [-1,101], ['25',75], [10,10], [null,100], [1e9,1], 'bad']) {
    table.dataset.pptFormat = JSON.stringify({ columns: invalid, rows: invalid })
    applyPptFormatting(root)
    expect(table.querySelectorAll('col')).toHaveLength(2)
    expect(table.rows[0].style.height).toBe('20%')
  }
  table.dataset.pptFormat = JSON.stringify({ rows: [100] })
  applyPptFormatting(root)
  expect(table.rows[0].style.height).toBe('20%')
})


test('table rendering settles under the document observer and preserves column nodes', async () => {
  const { root, element } = slide()
  element.innerHTML = '<table class="ppt-slide-table"><tbody><tr><td>A</td><td>B</td></tr></tbody></table>'
  const table = element.firstElementChild
  table.dataset.pptFormat = JSON.stringify({ columns: [25,75] })
  const mutations = []
  const observer = new MutationObserver(records => mutations.push(...records))
  observer.observe(table, { childList: true, subtree: true })
  try {
    // Bounded microtask turns let the real document observer run without hanging
    // the test runner if rendering starts an endless mutation feedback loop.
    for (let turn = 0; turn < 10; turn++) await Promise.resolve()
    const group = table.querySelector('colgroup')
    const column = group.firstElementChild
    expect(column.style.width).toBe('25%')
    expect(mutations).toHaveLength(1)
    applyPptFormatting(root)
    document.dispatchEvent(new window.Event('turbo:load'))
    for (let turn = 0; turn < 10; turn++) await Promise.resolve()
    expect(table.querySelector('colgroup')).toBe(group)
    expect(group.firstElementChild).toBe(column)
    expect(mutations).toHaveLength(1)

    table.dataset.pptFormat = JSON.stringify({ columns: [40,60] })
    applyPptFormatting(root)
    expect(group.firstElementChild).toBe(column)
    expect(column.style.width).toBe('40%')
    table.dataset.pptFormat = JSON.stringify({ columns: [100] })
    applyPptFormatting(root)
    for (let turn = 0; turn < 10; turn++) await Promise.resolve()
    expect(table.querySelectorAll('colgroup')).toHaveLength(1)
    expect(table.querySelectorAll('col')).toHaveLength(1)
    expect(table.querySelector('col').style.width).toBe('100%')
    expect(mutations).toHaveLength(3)
  } finally {
    observer.disconnect()
    root.remove()
  }
})


test('applies responsive hanging indentation and explicit zero overrides', () => {
  const { root, element } = slide()
  const paragraph = element.querySelector('p')
  paragraph.textContent = '• Wrapped list item'
  paragraph.dataset.pptFormat = JSON.stringify({ marginLeft: 6, textIndent: -1.5 })
  applyPptFormatting(root)
  expect(paragraph.style.marginLeft).toBe('6cqw')
  expect(paragraph.style.textIndent).toBe('-1.5cqw')
  root.style.width = '400px'
  applyPptFormatting(root)
  expect(paragraph.style.marginLeft).toBe('6cqw')
  paragraph.dataset.pptFormat = JSON.stringify({ marginLeft: 0, textIndent: 0 })
  applyPptFormatting(root)
  expect(paragraph.style.marginLeft).toBe('0cqw')
  expect(paragraph.style.textIndent).toBe('0cqw')
})

test('rejects invalid paragraph indentation while permitting bounded positive indents', () => {
  for (const [marginLeft, textIndent] of [[-1, -101], [101, 101], ['2', '3'], [null, null], ['0;background:red', 'url(x)']]) {
    const {root, element} = slide({marginLeft, textIndent})
    applyPptFormatting(root)
    expect(element.getAttribute('style')).toBeNull()
  }
  const {root, element} = slide({marginLeft:100, textIndent:100})
  applyPptFormatting(root)
  expect(element.style.marginLeft).toBe('100cqw')
  expect(element.style.textIndent).toBe('100cqw')
})


test('applies resolved theme fonts as bounded literal font families', () => {
  for (const font of ['Cambria', 'Aptos', 'Times New Roman', '맑은 고딕', 'Source Sans 3', 'A'.repeat(100)]) {
    const { root, element } = slide({ font })
    applyPptFormatting(root)
    expect(element.style.fontFamily).toContain(font)
    expect(element.style.fontFamily).toContain('sans-serif')
  }
  for (const font of ['+mn-lt', '+mj-lt', 'Arial; color:red', 'A"', 'url(https://invalid)', 'A'.repeat(101), '', null, 42, 'Font\n', 'constructor', 'toString']) {
    const { root, element } = slide({ font })
    applyPptFormatting(root)
    expect(element.style.fontFamily).toBe('')
  }
})

test('renders explicit noFill as transparent and rejects nonboolean values', () => {
  const { root, element } = slide({ noFill: true, color: '#112233', anchor: 'ctr', insets: [0,3,4,0] })
  applyPptFormatting(root)
  expect(element.style.color).toBe('transparent')
  expect(element.style.justifyContent).toBe('center')
  expect(element.style.padding).toBe('3cqw 4cqw 0cqw 0cqw')
  for (const noFill of [false, 'true', 1, 'transparent']) {
    element.dataset.pptFormat = JSON.stringify({ noFill, color: '#445566' })
    applyPptFormatting(root)
    expect(element.style.color).toBe('rgb(68, 85, 102)')
  }
})

test('applies independent alpha to fills strokes and text without fading children', () => {
  const { element } = slide({fill:'#ff000080',color:'#0000ff00',stroke:'#00ff0040',strokeWidth:0.2})
  applyPptFormatting()
  expect(element.style.backgroundColor).toBe('rgba(255, 0, 0, 0.5)')
  expect(element.style.color).toBe('rgba(0, 0, 255, 0)')
  expect(element.style.boxShadow).toContain('#00ff0040')
  expect(element.style.opacity).toBe('')
  for (const color of ['#1234567','#123456789','#123456zz','#12345680; color:red',{},null]) {
    const { element: invalid } = slide({fill:color,color,stroke:color,strokeWidth:0.2})
    applyPptFormatting()
    expect(invalid.getAttribute('style')).toBeNull()
  }
})

// Renders every artboard of the canvas source in ../source to a static HTML page.
const fs = require('fs');
const path = require('path');
const [src, out] = process.argv.slice(2);
const read = (f) => fs.readFileSync(path.join(src, f), 'utf8');

function component(file, props) {
  const s = read(file);
  const js = s.match(/data-dc-script[^>]*>([\s\S]*?)<\/script>/)[1];
  const Component = new Function('DCLogic', js + ';return Component')(class { setState(p) { Object.assign(this.state, p); } });
  const c = new Component();
  c.props = props;
  return { vals: c.renderVals(), template: s.match(/<x-dc>([\s\S]*)<\/x-dc>/)[1] };
}

function parse(template) {
  const root = { kids: [] };
  const stack = [root];
  for (const part of template.split(/(<sc-(?:if|for)\b[^>]*>|<\/sc-(?:if|for)>)/)) {
    if (part.startsWith('</sc-')) stack.pop();
    else if (part.startsWith('<sc-')) {
      const node = { kids: [], tag: part.startsWith('<sc-if') ? 'if' : 'for', from: part.match(/(?:value|list)="\{\{([\w.]+)\}\}"/)[1], as: (part.match(/ as="(\w+)"/) || [])[1] };
      stack[stack.length - 1].kids.push(node);
      stack.push(node);
    } else stack[stack.length - 1].kids.push(part);
  }
  return root;
}

const get = (scope, ref) => ref.split('.').reduce((v, k) => (v == null ? v : v[k]), scope);
const escape = (v) => String(v == null ? '' : v).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;');
const css = (o) => Object.entries(o || {}).map(([k, v]) => k.replace(/[A-Z]/g, (c) => '-' + c.toLowerCase()) + ':' + v).join(';');

function fill(text, scope) {
  return text
    .replace(/<textarea([^>]*?) value="\{\{([\w.]+)\}\}"([^>]*)><\/textarea>/g, (m, a, ref, b) => `<textarea${a}${b}>${escape(get(scope, ref))}</textarea>`)
    .replace(/ on[A-Z]\w*="\{\{[\w.]+\}\}"/g, '')
    .replace(/style="\{\{([\w.]+)\}\}"/g, (m, ref) => `style="${escape(css(get(scope, ref)))}"`)
    .replace(/\{\{([\w.]+)\}\}/g, (m, ref) => escape(get(scope, ref)));
}

function render(node, scope) {
  return node.kids.map((kid) => {
    if (typeof kid === 'string') return fill(kid, scope);
    if (kid.tag === 'if') return get(scope, kid.from) ? render(kid, scope) : '';
    return (get(scope, kid.from) || []).map((item) => render(kid, Object.assign({}, scope, { [kid.as]: item }))).join('');
  }).join('');
}

const canvas = JSON.parse(read('canvas.json'));
fs.mkdirSync(out, { recursive: true });
const boards = [];
for (const [file, board] of Object.entries(canvas.boards)) {
  const source = read(file);
  const wrapped = source.match(/<dc-import[^>]*name="Main"[^>]*>/);
  const start = wrapped ? wrapped[0].match(/start="(\w+)"/)[1] : 'actionable';
  const { vals, template } = component(wrapped ? 'Main.dc.html' : file, { start });
  // Stylesheets the board links beside the design system's, such as a canvas's own shared sheet.
  const sheets = [...source.split('<x-dc>')[0].matchAll(/<link rel="stylesheet" href="([^":]+)">/g)].map((m) => m[1]).filter((href) => !href.startsWith('ds/')).map((href) => `<link rel="stylesheet" href="../../source/${href}">`).join('');
  const helmet = template.match(/<helmet>([\s\S]*?)<\/helmet>/)[1];
  const body = render(parse(template.replace(/<helmet>[\s\S]*?<\/helmet>/, '')), vals);
  const name = file.replace('.dc.html', '');
  fs.writeFileSync(path.join(out, name + '.html'), `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>${escape(board.title)}</title><link rel="stylesheet" href="../../source/ds/jeeves/colors_and_type.css">${sheets}${helmet}</head><body>${body}</body></html>\n`);
  boards.push({ name, title: board.title, x: board.x, y: board.y });
}
fs.writeFileSync(path.join(out, 'boards.json'), JSON.stringify(boards, null, 1) + '\n');
console.log(boards.length + ' screens: ' + boards.map((b) => b.name).join(' '));

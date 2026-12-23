// 页面上的示范，和应用里的手势一样：选中哪几个字，动作条就到哪几个字上面。
const stage = document.querySelector('.stage');
const title = stage.querySelector('h1');
const preset = title.querySelector('mark');
const bar = stage.querySelector('.bar');
const note = document.querySelector('.note');
const hint = note.textContent;
let picked = '';

function reset() {
  note.textContent = hint;
  for (const button of bar.children) button.setAttribute('aria-pressed', 'false');
}

function follow() {
  const selection = getSelection();
  const words = selection.toString().trim();
  const range = selection.rangeCount ? selection.getRangeAt(0) : null;
  const inside = Boolean(range && words && title.contains(range.commonAncestorContainer));
  if (inside ? words !== picked : picked) reset();
  picked = inside ? words : '';
  stage.toggleAttribute('data-picked', inside);
  const target = (inside ? range : preset).getClientRects()[0];
  const host = stage.getBoundingClientRect();
  if (!target) return;
  const left = Math.max(0, Math.min(target.left - host.left, host.width - bar.offsetWidth));
  bar.style.transform = `translate(${left}px, ${target.top - host.top - bar.offsetHeight - 12}px)`;
}

let timer;
const later = () => { clearTimeout(timer); timer = setTimeout(follow, 160); };
document.addEventListener('selectionchange', later);
addEventListener('resize', later);
document.fonts.ready.then(follow);

// 点按钮时别把选中的字弄丢。
bar.addEventListener('mousedown', (event) => event.preventDefault());
bar.addEventListener('click', async (event) => {
  const button = event.target.closest('button');
  if (!button) return;
  reset();
  button.setAttribute('aria-pressed', 'true');
  if (button.dataset.note) { note.textContent = button.dataset.note; return; }
  try {
    await navigator.clipboard.writeText(picked || preset.textContent);
    note.textContent = '已复制，这个是真的。在应用里，它还会进剪贴板历史。';
  } catch {
    note.textContent = '浏览器没有允许复制，按 ⌘C 也一样。';
  }
});

// 页头的链接指向收起的说明时，顺便打开它。
function reveal() {
  const target = location.hash && document.getElementById(location.hash.slice(1));
  if (target instanceof HTMLDetailsElement) target.open = true;
}
addEventListener('hashchange', reveal);
reveal();

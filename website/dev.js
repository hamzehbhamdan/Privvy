// The developer page: a terminal that plays real `finances` output, and the session's own welcome demo.
(function () {
  const D = window.FIN_DEV;
  if (!D) return;
  const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const $ = (id) => document.getElementById(id);
  const PROMPT = '<span class="p">$</span> ';
  const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

  // ---- One-shot commands ----
  const NOTES = {
    ask: 'Ask picks your question with Apple Intelligence; here that pick was scripted.',
    status: 'Status with example settings.',
    'tx-merchant': 'Filters can be combined, and totals cover every match.',
  };
  const list = $('cmdlist'), term = $('term'), note = $('cmdnote');
  let current = D.cmds[0], fmt = 'table', typing = 0;

  D.cmds.forEach((c) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.textContent = c.cmd.replace(/^finances /, '');
    b.setAttribute('aria-pressed', 'false');
    b.addEventListener('click', () => show(c, true));
    c.button = b;
    list.appendChild(b);
  });
  document.querySelectorAll('[data-fmt]').forEach((b) => b.addEventListener('click', () => {
    fmt = b.dataset.fmt;
    document.querySelectorAll('[data-fmt]').forEach((x) => x.setAttribute('aria-pressed', String(x === b)));
    show(current, true);
  }));

  function show(c, animate) {
    current = c;
    D.cmds.forEach((x) => x.button.setAttribute('aria-pressed', String(x === c)));
    note.textContent = NOTES[c.id] || '';
    const line = c.cmd + (fmt === 'json' ? ' --json' : '');
    const body = fmt === 'json' ? c.json : c.table;
    // JSON is one long line, and so is an answer: a terminal wraps them. Tables keep their columns and fit the width.
    term.classList.toggle('wrap', fmt === 'json' || c.cols > 120);
    term.style.setProperty('--cols', Math.max(c.cols, line.length + 2));
    const done = () => { term.innerHTML = PROMPT + esc(line) + '\n' + body + '\n' + PROMPT + '<span class="cur"></span>'; };
    const run = ++typing;
    if (!animate || reduce) return done();
    let i = 0;
    (function step() {
      if (run !== typing) return;
      term.innerHTML = PROMPT + esc(line.slice(0, i)) + '<span class="cur"></span>';
      if (i++ < line.length) setTimeout(step, 18 + Math.random() * 30);
      else setTimeout(() => { if (run === typing) done(); }, 260);
    })();
  }
  show(current, false);

  // ---- Fixed snippets ----
  $('lockedjson').innerHTML = PROMPT + 'finances summary --json\n' + D.errLockedJSON + '\n' + PROMPT + 'echo $?\n3';
  $('wire').innerHTML = '<span class="y">' + D.wireHeader + '</span>  <span class="k">' + D.wireBody.replace(/<span class="k">|<\/span>/g, '') + '</span>';
  $('helptext').innerHTML = PROMPT + 'finances help\n' + D.help;
  $('helptext').style.setProperty('--cols', Math.max(...$('helptext').textContent.split('\n').map((l) => l.length)));

  // ---- The session's welcome demo ----
  const screen = $('screen'), playBtn = $('playbtn'), pos = $('playpos');
  let look = 'inline', i = 0, timer = 0, playing = !reduce, inView = false;
  const frames = () => D.frames[look];
  function draw() {
    const [, ids] = frames()[i];
    screen.innerHTML = ids.map((n) => D.lines[n]).join('\n');
    pos.textContent = 'Step ' + (i + 1) + ' of ' + frames().length;
  }
  function schedule() {
    clearTimeout(timer);
    if (!playing || !inView) return;
    const ms = frames()[i][0] + (i === frames().length - 1 ? 2400 : 0);
    timer = setTimeout(() => { i = (i + 1) % frames().length; draw(); schedule(); }, ms);
  }
  function setPlaying(p) {
    playing = p;
    playBtn.setAttribute('aria-label', p ? 'Pause the demo' : 'Play the demo');
    playBtn.querySelector('span').textContent = p ? 'Pause' : 'Play';
    playBtn.querySelector('path').setAttribute('d', p ? 'M7 5h4v14H7zM13 5h4v14h-4z' : 'M8 5v14l11-7z');
    schedule();
  }
  playBtn.addEventListener('click', () => {
    if (!playing && i === frames().length - 1) { i = 0; draw(); }
    setPlaying(!playing);
  });
  $('restartbtn').addEventListener('click', () => { i = 0; draw(); setPlaying(true); });
  document.querySelectorAll('[data-look]').forEach((b) => b.addEventListener('click', () => {
    if (look === b.dataset.look) return;
    look = b.dataset.look;
    document.querySelectorAll('[data-look]').forEach((x) => x.setAttribute('aria-selected', String(x === b)));
    i = reduce ? (look === 'inline' ? 44 : 51) : 0;
    draw(); schedule();
  }));
  // With reduced motion, open on the answer rather than an empty box, and wait for Play.
  i = reduce ? 44 : 0;
  draw();
  setPlaying(playing);
  new IntersectionObserver((es) => { inView = es[0].isIntersecting; schedule(); }, { threshold: 0.25 }).observe(screen);
})();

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
    ask: 'Apple Intelligence works out which question you mean, and code works out every figure. This page can\'t run Apple Intelligence, so that one step was scripted.',
    tx: 'Filter by merchant, category, account, amount or date, and the totals cover every match.',
  };
  const list = $('cmdlist'), term = $('term'), note = $('cmdnote');
  let current = D.cmds[0], fmt = 'table', typing = 0, started = false;

  D.cmds.forEach((c) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.textContent = c.cmd.replace(/^finances /, '').split(' ')[0];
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
    started = true;
    D.cmds.forEach((x) => x.button.setAttribute('aria-pressed', String(x === c)));
    note.textContent = NOTES[c.id] || '';
    const line = c.cmd + (fmt === 'json' ? ' --json | jq' : '');
    const body = fmt === 'json' ? c.json : c.table;
    // JSON and long answers wrap, as in a terminal. Tables keep their columns and fit the width. Long JSON scrolls
    // inside the terminal, with a fade while there's more below.
    term.classList.toggle('wrap', fmt === 'json' || c.cols > 120);
    term.classList.toggle('json', fmt === 'json');
    term.scrollTop = 0;
    fade();
    term.style.setProperty('--cols', Math.max(c.cols, line.length + 2));
    const done = () => { term.innerHTML = PROMPT + esc(line) + '\n' + body + '\n' + PROMPT + '<span class="cur"></span>'; fade(); };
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
  function fade() {
    term.parentElement.classList.toggle('below', term.scrollHeight - term.scrollTop - term.clientHeight > 4);
  }
  term.addEventListener('scroll', fade, { passive: true });

  // Start on an empty prompt, and type the first command once the terminal is on screen.
  if (reduce) show(current, false);
  else {
    term.innerHTML = PROMPT + '<span class="cur"></span>';
    const io = new IntersectionObserver((es) => {
      if (!es[0].isIntersecting) return;
      io.disconnect();
      setTimeout(() => { if (!started) show(current, true); }, 400);
    }, { threshold: 0.6 });
    io.observe(term);
  }

  // ---- How it reaches the app: tap a check to make it fail, and the terminal shows what really happens ----
  const conn = $('conn'), checks = [...conn.querySelectorAll('.ck')];
  const pass = [true, true, true];
  const ACCESS_OFF = 'finances: Command-line access is off. Turn it on in Finances › Settings › General.';
  const CUR = '<span class="cur"></span>';
  const OUT = [
    { bar: 'Another program', exit: 'no answer', term: PROMPT + 'nc -U finances.sock\n' + PROMPT + CUR,
      note: 'Anything that isn\'t the genuine tool, like this plain socket client, gets nothing: the app hangs up before reading or sending a byte.' },
    { bar: 'Terminal', exit: 'exit 4', term: PROMPT + 'finances summary\n' + esc(ACCESS_OFF) + '\n' + PROMPT + CUR,
      note: 'Every command gets this, and the app checks it before it opens any data.' },
    { bar: 'A script', exit: 'exit 3', term: PROMPT + 'finances summary\n' + D.errLocked + '\n' + PROMPT + CUR,
      note: 'From a script it stops at once. At a terminal it says “Waiting for Touch ID on your Mac…” and the app asks.' },
    // A real jq run on the demo data's summary --json.
    { bar: 'A script', exit: 'exit 0', term: PROMPT + 'finances summary --json | jq .netWorthCents\n10697323\n' + PROMPT + CUR,
      note: 'All three pass, so the app answers.' },
  ];
  const MARK = { pass: '✓', fail: '✕', skip: '–' };
  function drawChecks() {
    const f = pass.indexOf(false);
    checks.forEach((c, i) => {
      const state = f >= 0 && i > f ? 'skip' : pass[i] ? 'pass' : 'fail';
      c.dataset.state = state;
      c.querySelector('.st').textContent = MARK[state];
      c.setAttribute('aria-pressed', String(!pass[i]));
    });
    conn.classList.toggle('failed', f >= 0);
    conn.classList.toggle('cut', f === 0);
    conn.classList.toggle('err', f > 0);
    const o = OUT[f < 0 ? 3 : f];
    $('rbar').textContent = o.bar;
    $('rexit').textContent = o.exit;
    $('result').classList.toggle('bad', f >= 0);
    $('rterm').innerHTML = o.term;
    $('rnote').textContent = o.note;
  }
  checks.forEach((c, i) => c.addEventListener('click', () => { pass[i] = !pass[i]; drawChecks(); }));
  drawChecks();
  // The request and answer dots move only while the diagram is on screen.
  new IntersectionObserver((es) => conn.classList.toggle('live', es[0].isIntersecting)).observe(conn);

  // ---- Setup: copy the install command ----
  $('copybtn').addEventListener('click', () => {
    const btn = $('copybtn');
    const done = (t) => { btn.textContent = t; setTimeout(() => { btn.textContent = 'Copy'; }, 1600); };
    if (navigator.clipboard) navigator.clipboard.writeText($('inst').textContent).then(() => done('Copied'), () => done('Select it to copy'));
    else done('Select it to copy');
  });

  // ---- The session's welcome demo ----
  const screen = $('screen'), playBtn = $('playbtn');
  let look = 'inline', i = 0, timer = 0, playing = !reduce, inView = false;
  const frames = () => D.frames[look];
  function draw() {
    const [, ids] = frames()[i];
    screen.innerHTML = ids.map((n) => D.lines[n]).join('\n');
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
  new IntersectionObserver((es) => { inView = es[0].isIntersecting; schedule(); }, { threshold: 0.5 }).observe(screen);
})();

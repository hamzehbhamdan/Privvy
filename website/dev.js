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

  // ---- Three checks: tap one to make it fail, and the terminal shows what really happens ----
  const gates = [...document.querySelectorAll('#gates .gate')];
  const pass = [true, true, true];
  const summary = D.cmds.find((c) => c.id === 'summary');
  const ACCESS_OFF = 'finances: Command-line access is off. Turn it on in Finances › Settings › General.';
  const OUT = [
    { bar: 'Another program', term: PROMPT + 'nc -U finances.sock\n' + PROMPT + '<span class="cur"></span>',
      note: 'Anything that isn\'t the genuine tool, like this plain socket client, gets nothing back: the app closes the connection before reading or sending a byte.' },
    { bar: 'Terminal', term: PROMPT + 'finances summary\n' + esc(ACCESS_OFF) + '\n' + PROMPT + 'echo $?\n4\n' + PROMPT + '<span class="cur"></span>',
      note: 'Every command gets this, before any data is opened.' },
    { bar: 'A script', term: PROMPT + 'finances summary\n' + D.errLocked + '\n' + PROMPT + 'echo $?\n3\n' + PROMPT + '<span class="cur"></span>',
      note: 'From a script it stops at once. At a terminal it says “Waiting for Touch ID on your Mac…” and the app asks.' },
    { bar: 'Terminal · demo data', term: PROMPT + 'finances summary\n' + summary.table.split('\n\n')[0] + '\n' + PROMPT + '<span class="cur"></span>',
      note: 'All three pass, so the app answers (the top of the summary).' },
  ];
  const ST = { pass: 'Passes', fail: 'Fails', skip: 'Not reached', yes: 'Answered', no: 'No answer' };
  function drawGates() {
    const f = pass.indexOf(false);
    gates.forEach((g, i) => {
      const state = i === 3 ? (f < 0 ? 'yes' : 'no') : f >= 0 && i > f ? 'skip' : pass[i] ? 'pass' : 'fail';
      g.dataset.state = state;
      g.querySelector('.st').textContent = ST[state];
      if (i < 3) g.setAttribute('aria-pressed', String(pass[i]));
    });
    const o = OUT[f < 0 ? 3 : f];
    $('gatebar').textContent = o.bar;
    $('gateterm').innerHTML = o.term;
    // Error lines wrap like a terminal's; the summary table keeps its columns and fits the width.
    $('gateterm').classList.toggle('wrap', f >= 0);
    $('gateterm').style.setProperty('--cols', summary.cols);
    $('gatenote').textContent = o.note;
  }
  gates.slice(0, 3).forEach((g, i) => g.addEventListener('click', () => { pass[i] = !pass[i]; drawGates(); }));
  drawGates();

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

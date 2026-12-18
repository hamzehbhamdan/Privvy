// The encryption page: the map from your bank to your Mac, a step-through of pairing, the iCloud / Nearby switch with a map of the bundle header, and a
// sample recovery key.
(function () {
  const $ = (id) => document.getElementById(id);

  // ---- From your bank to your Mac: the dots move only while the map is on screen. ----
  document.querySelectorAll('.trip').forEach((trip) => {
    if ('IntersectionObserver' in window)
      new IntersectionObserver((es) => trip.classList.toggle('live', es[0].isIntersecting)).observe(trip);
    else trip.classList.add('live');
  });

  // ---- Pairing, step by step. Screens show only the app's own words; the rest is in the caption. ----
  const ICON = '<img src="images/icon.png" alt="" class="jicon">';
  const LOCK = '<svg width="34" height="34" viewBox="0 0 24 24" fill="none" stroke="#487265" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="5" y="11" width="14" height="10" rx="2"></rect><path d="M8 11V8a4 4 0 0 1 8 0v3"></path></svg>';
  const CHECK = '<svg width="34" height="34" viewBox="0 0 24 24" fill="none" stroke="#487265" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"></circle><path d="M8 12.5l2.7 2.7L16 10"></path></svg>';
  const qr = (() => { // A decorative code: three finder squares and seeded noise. It encodes nothing.
    let a = 11, cells = '';
    const rnd = () => ((a = (a * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff);
    const finder = (x, y) => x < 7 && y < 7 || x > 13 && y < 7 || x < 7 && y > 13;
    for (let y = 0; y < 21; y++) for (let x = 0; x < 21; x++) {
      let on;
      if (finder(x, y)) { const fx = x > 13 ? x - 14 : x, fy = y > 13 ? y - 14 : y; on = fx === 0 || fx === 6 || fy === 0 || fy === 6 || (fx > 1 && fx < 5 && fy > 1 && fy < 5); }
      else on = rnd() > 0.52;
      if (on) cells += `<rect x="${x}" y="${y}" width="1" height="1"/>`;
    }
    return `<svg viewBox="-1 -1 23 23" class="jqr" fill="#292C33" shape-rendering="crispEdges">${cells}</svg>`;
  })();
  const SCREENS = {
    idle: `<div class="jc">${ICON}</div>`,
    scan: `<div class="jc"><div class="jview">${qr}</div></div>`,
    confirm: `<div class="jc">${ICON}<div class="jalert"><b>Add “MacBook Pro”?</b><span><i>Cancel</i><i class="add">Add</i></span></div></div>`,
    sealed: `<div class="jc">${LOCK}</div>`,
    joined: `<div class="jc">${CHECK}</div>`,
    code: `<div class="jc"><small>Scan this with Finances on your iPhone.</small>${qr}<small class="dim">Works once · 1:52 left</small></div>`,
    wait: `<div class="jc">${ICON}<small>Waiting for your iPhone to confirm…</small></div>`,
    done: `<div class="jc">${CHECK}<small>Joined. Syncing…</small></div>`,
  };
  const STEPS = [
    { t: 'Your Mac shows a code', p: 'idle', m: 'code', w: '', pay: '',
      x: 'The Mac shows a code for your iPhone to scan. Inside: the Mac\'s device ID, a network name for this one pairing, and a 32-byte secret made for this code alone. Never a key. It works once, and only for 2 minutes.' },
    { t: 'Your iPhone scans it', p: 'scan', m: 'code', w: 'both', pay: 'TLS keyed by the code',
      x: 'The iPhone connects to the Mac directly over your local network, even if you sync through iCloud. The connection\'s key comes from the code\'s secret, so nothing moves until both sides prove they saw the same code. The code is now spent: anyone else who scans it gets “That code was already used. Show a new one.”' },
    { t: 'The Mac introduces itself', p: 'scan', m: 'wait', w: 'left', pay: 'ID · name · public key',
      x: 'It sends its device ID, its name and the public half of its X-Wing key. The private half never leaves the Mac.' },
    { t: 'You confirm on your iPhone', p: 'confirm', m: 'wait', w: '', pay: '',
      x: 'Only the main device, the one with your bank links, can add a device, and it always asks you first. The Mac waits.' },
    { t: 'The iPhone sends the group, sealed', p: 'sealed', m: 'wait', w: 'right', pay: 'sync key, sealed to this Mac',
      x: 'The sync key, the member list and the iPhone\'s public signing key travel sealed with HPKE to the Mac\'s X-Wing key, so only that Mac can open them. An HMAC keyed by the code\'s secret is checked before anything is opened. The iPhone signs the new member list with ML-DSA-65 and Ed25519.' },
    { t: 'Joined', p: 'joined', m: 'done', w: '', pay: '',
      x: 'The Mac checks both signatures, keeps the group in its Keychain and starts syncing. The two now share a key that was never shown, and never crossed the network unsealed.' },
  ];
  const list = $('jsteps');
  let step = 0;
  STEPS.forEach((s, i) => {
    const li = document.createElement('li');
    const b = document.createElement('button');
    b.type = 'button';
    b.innerHTML = `<span class="n">${i + 1}</span><span class="t">${s.t}</span>`;
    b.addEventListener('click', () => go(i));
    li.appendChild(b);
    list.appendChild(li);
  });
  function go(i) {
    step = Math.max(0, Math.min(STEPS.length - 1, i));
    const s = STEPS[step];
    list.querySelectorAll('button').forEach((b, j) => {
      b.setAttribute('aria-current', j === step ? 'step' : 'false');
      b.classList.toggle('past', j < step);
    });
    // On a phone the steps are one row that scrolls sideways: keep the current one in view, without moving the page.
    const cur = list.querySelectorAll('button')[step], lr = list.getBoundingClientRect(), br = cur.getBoundingClientRect();
    if (list.scrollWidth > list.clientWidth && (br.left < lr.left || br.right > lr.right))
      list.scrollTo({ left: list.scrollLeft + br.left - lr.left - (lr.width - br.width) / 2, behavior: 'smooth' });
    $('jphone').innerHTML = SCREENS[s.p];
    $('jmac').innerHTML = SCREENS[s.m];
    $('jline').className = 'jline ' + s.w;
    $('jpay').textContent = s.pay;
    $('jpay').classList.toggle('on', !!s.pay);
    $('jtitle').textContent = (step + 1) + '. ' + s.t;
    $('jtext').textContent = s.x;
    $('jpos').textContent = 'Step ' + (step + 1) + ' of ' + STEPS.length;
    $('jprev').disabled = step === 0;
    $('jnext').textContent = step === STEPS.length - 1 ? 'Start again' : 'Next';
  }
  $('jprev').addEventListener('click', () => go(step - 1));
  $('jnext').addEventListener('click', () => go(step === STEPS.length - 1 ? 0 : step + 1));
  go(0);

  // ---- The 86-byte bundle header ----
  let seed = 7;
  const rnd = () => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed >> 16 & 0xff; };
  const bytes = (n) => Array.from({ length: n }, rnd);
  const FIELDS = [
    { n: 'Magic', b: [0x46, 0x53, 0x42, 0x32], c: '#9DCBB6', x: 'The letters FSB2, marking a Finances sync bundle.' },
    { n: 'Version', b: [2], c: '#E9C46A', x: 'The format version, 2. Anything else is refused: there\'s no older format to fall back to.' },
    { n: 'Group ID', b: bytes(16), c: '#7FB2E5', x: 'Which group this belongs to: 16 random bytes made when sync was set up.' },
    { n: 'Epoch', b: [0, 0, 0, 3], c: '#F08B7A', x: 'Which sync key sealed it. The epoch picks the key, so nothing is ever opened by trial and error, and a bundle from an older epoch is ignored.' },
    { n: 'Device ID', b: bytes(16), c: '#C3A6E8', x: 'Which device sent it: 16 random bytes that say nothing about the device.' },
    { n: 'Role', b: [0], c: '#E6A2C8', x: 'Whether an iPhone (0) or a Mac (1) sent it.' },
    { n: 'Upload number', b: [0, 0, 0, 0, 0, 0, 0, 42], c: '#8FD3C8', x: 'Goes up with every upload. Each device refuses anything older than the newest it has accepted from this sender, so an old bundle can\'t be replayed.' },
    { n: 'Salt', b: bytes(32), c: '#B8C27A', x: '32 fresh random bytes. With the sender, the epoch and the upload number, they make this bundle\'s own key from the sync key, so no two bundles share one.' },
    { n: 'Piece count', b: [0, 0, 0, 1], c: '#F0B37A', x: 'How many pieces follow, from 1 to 128. Each piece is also bound to its own index and to whether it\'s the last, so none can go missing.' },
  ];
  const hdr = $('hdr');
  const legend = document.createElement('div');
  legend.className = 'hlegend';
  const grid = document.createElement('div');
  grid.className = 'hgrid mono';
  grid.setAttribute('aria-hidden', 'true');
  FIELDS.forEach((f, i) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.style.setProperty('--c', f.c);
    b.innerHTML = `<i></i>${f.n}<span>${f.b.length}</span>`;
    b.addEventListener('click', () => pick(i));
    f.button = b;
    legend.appendChild(b);
    f.b.forEach((v) => {
      const c = document.createElement('span');
      c.textContent = v.toString(16).padStart(2, '0').toUpperCase();
      c.style.setProperty('--c', f.c);
      c.dataset.f = i;
      c.addEventListener('click', () => pick(i));
      grid.appendChild(c);
    });
  });
  hdr.append(grid, legend);
  function pick(i) {
    const f = FIELDS[i];
    FIELDS.forEach((g, j) => g.button.setAttribute('aria-pressed', String(j === i)));
    grid.querySelectorAll('span').forEach((c) => c.classList.toggle('dim', +c.dataset.f !== i));
    let at = 0;
    for (let j = 0; j < i; j++) at += FIELDS[j].b.length;
    $('hdrsize').textContent = f.b.length === 1 ? 'Byte ' + (at + 1) : 'Bytes ' + (at + 1) + '–' + (at + f.b.length);
    $('hdrname').textContent = f.n;
    $('hdrtext').textContent = f.x;
  }
  pick(3);

  // ---- iCloud or Nearby: one tab at a time. #icloud and #nearby links open their tab. ----
  const tabs = [...document.querySelectorAll('.ways [role=tab]')];
  function show(id, focus) {
    tabs.forEach((t) => {
      const on = t.getAttribute('aria-controls') === id;
      t.setAttribute('aria-selected', String(on));
      t.tabIndex = on ? 0 : -1;
      $(t.getAttribute('aria-controls')).hidden = !on;
      if (on && focus) t.focus();
    });
  }
  tabs.forEach((t, i) => {
    t.addEventListener('click', () => show(t.getAttribute('aria-controls')));
    t.addEventListener('keydown', (e) => {
      if (e.key !== 'ArrowRight' && e.key !== 'ArrowLeft') return;
      e.preventDefault();
      show(tabs[(i + (e.key === 'ArrowRight' ? 1 : tabs.length - 1)) % tabs.length].getAttribute('aria-controls'), true);
    });
  });
  function fromHash() {
    const id = location.hash.slice(1);
    if (id === 'icloud' || id === 'nearby') { show(id); $('sync').scrollIntoView(); }
  }
  addEventListener('hashchange', fromHash);
  fromHash();

  // ---- A sample recovery key, written exactly as the app writes one ----
  // Crockford base32 of the 32-byte seed, most significant bit first, with 4 zero pad bits (52 characters),
  // then the first 10 bits of SHA-256(seed) as 2 more; shown as 13 groups of 4 and the checksum, joined by "-".
  const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  function recoveryText(seed, digest) {
    let out = '', buf = 0, bits = 0;
    for (const byte of seed) {
      buf = (buf << 8) | byte; bits += 8;
      while (bits >= 5) { bits -= 5; out += ALPHABET[(buf >> bits) & 31]; }
      buf &= (1 << bits) - 1;
    }
    if (bits > 0) out += ALPHABET[(buf << (5 - bits)) & 31];
    const sum = (digest[0] << 2) | (digest[1] >> 6);
    out += ALPHABET[sum >> 5] + ALPHABET[sum & 31];
    return out.slice(0, 52).match(/.{4}/g).concat(out.slice(52)).join('-');
  }
  window.FIN_RECOVERY_TEXT = recoveryText;
  const rk = $('rk'), btn = $('rkbtn');
  async function make() {
    if (!(window.crypto && crypto.subtle)) { btn.hidden = true; return; }
    const seed = crypto.getRandomValues(new Uint8Array(32));
    const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', seed));
    const text = recoveryText(seed, digest);
    const groups = text.split('-');
    rk.innerHTML = groups.map((g, i) => i === 12 ? `<b>${g}</b>` : i === 13 ? `<span class="rksum">${g}</span>` : g).join('<wbr>-');
  }
  btn.addEventListener('click', make);
  make();
})();

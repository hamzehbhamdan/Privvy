// Clickable phone previews, built from real screenshots of the app's demo mode.
// Each `.proto` screen gets its start screen from data-start; every spot you can tap is listed below
// in percent of one screenful, so the screenshots stay the only source of what the app looks like.
// The tab screens are tall: several screenshots of one scroll joined into one image, with the status
// bar and tab bar laid on top so they stay put while the content scrolls.
(() => {
  document.documentElement.classList.add('js');
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');

  const spot = (go, x, y, w, h, label, more) => ({ go, x, y, w, h, label, ...more });
  const TABS = [
    spot('home', 7.6, 90.9, 18, 6.7, 'Home tab', { tab: true }),
    spot('spending', 25.7, 90.9, 16, 6.7, 'Spending tab', { tab: true }),
    spot('budget', 41.6, 90.9, 16.6, 6.7, 'Budget tab', { tab: true }),
    spot('investments', 58.3, 90.9, 16, 6.7, 'Investments tab', { tab: true }),
    spot('accounts', 74.2, 90.9, 18, 6.7, 'Accounts tab', { tab: true }),
  ];
  const ASK = spot('ask', 85, 7.1, 11.1, 5.1, 'Open Ask', { anim: 'up', round: true });
  const sections = (y) => [
    spot('spending', 4.9, y, 20.2, 3.7, 'Spending overview', { round: true }),
    spot('transactions', 25.8, y, 25.2, 3.7, 'Transactions', { round: true }),
    spot('recurring', 51.6, y, 21.5, 3.7, 'Recurring bills', { round: true }),
    spot('reports', 73.5, y, 18, 3.7, 'Reports', { round: true }),
  ];
  const CLOSE = spot('@close', 88.3, 8.7, 8.9, 4.1, 'Close Ask', { anim: 'down', round: true });
  // Ask's chat: the field and Send at the foot, the green words of the answer's question near the top.
  const FIELD = (go, label, more) => spot(go, 4.0, 90.0, 78.9, 4.9, label, { round: true, ...more });

  // `tall` is the image's height at 720 wide; `content` spots scroll with it, `fixed` ones stay on the glass.
  const SCREENS = {
    home: {
      src: 'images/s-home-full.webp', tall: 3213, name: 'Home',
      alt: 'The Finances Home screen in demo mode: net worth of $108,473, spending this week, the budget, the next seven days and the latest transactions',
      content: [ASK],
      fixed: TABS,
    },
    spending: {
      src: 'images/s-spending-full.webp', tall: 3829, name: 'Spending',
      alt: 'Spending overview: $2,859 so far this month against November and a $3,600 plan, then categories, cash flow, income, card bills and top merchants',
      content: [ASK, ...sections(13.4)],
      fixed: TABS,
    },
    transactions: {
      src: 'images/s-transactions-full.webp', tall: 2728, name: 'Transactions',
      alt: 'Transactions: 958 of them, newest first, with search and pending tags',
      content: [ASK, ...sections(19.5)],
      fixed: TABS,
    },
    recurring: {
      src: 'images/s-recurring-full.webp', tall: 3238, name: 'Recurring',
      alt: 'Recurring: a December calendar marking paid, upcoming and late bills and the paycheck, then bills, subscriptions and income',
      content: [ASK, ...sections(13.4)],
      fixed: TABS,
    },
    reports: {
      src: 'images/s-reports-full.webp', tall: 3057, name: 'Reports',
      alt: 'Reports: income and spending over twelve months, 12-month totals of $75,086 income and $45,767 spending, top merchants and income sources',
      content: [ASK, ...sections(13.4)],
      fixed: TABS,
    },
    budget: {
      src: 'images/s-budget-full.webp', tall: 3580, name: 'Budget',
      alt: 'Budget for December 2026: $665 free to spend, $66 more spent than in November by this day, $37 safe per day, then each category against its plan',
      content: [ASK],
      fixed: TABS,
    },
    investments: {
      src: 'images/s-investments-full.webp', tall: 3966, name: 'Investments',
      alt: 'Investments: $66,487 invested, value over six months, allocation, each account\'s holdings and recent activity',
      content: [ASK],
      fixed: TABS,
    },
    accounts: {
      src: 'images/s-accounts-full.webp', tall: 2130, name: 'Accounts',
      alt: 'Accounts: Granite Card, Harbor Rewards, Lakeshore Bank and the investment accounts, each connected and synced just now',
      content: [ASK],
      fixed: TABS,
    },
    ask: {
      src: 'images/s-chat.webp', name: 'Ask', step: 0,
      alt: 'Ask: What would you like to know? Ask about your money in your own words.',
      fixed: [FIELD('typed', 'Type a question', { next: true, anim: 'fade' }), CLOSE],
    },
    typed: {
      src: 'images/s-chat_typed.webp', name: 'A typed question', step: 0,
      alt: 'The field holds the question: Where did my money go in November?',
      fixed: [spot('a', 85.0, 89.9, 11.0, 5.0, 'Send', { next: true, anim: 'up', round: true }), CLOSE],
    },
    a: {
      src: 'images/s-chat_answer.webp', name: 'The answer', step: 1,
      alt: 'Answering: Where did my money go in November? You spent $3,733.11 in November, by category',
      fixed: [
        spot('pick', 59.2, 24.8, 29.5, 3.1, 'Change "in November"', { next: true, anim: 'up', round: true }),
        FIELD('f', 'Ask a follow-up: And October?', { anim: 'up' }), CLOSE,
      ],
    },
    pick: {
      src: 'images/s-chat_pick.webp', name: 'Pick a period', step: 2,
      alt: 'The Period list for the green words: this month, November (picked), October and earlier months',
      fixed: [
        spot('a2', 0, 0, 100, 47.8, 'Close the list', { anim: 'down', quiet: true }),
        spot('a2', 82.9, 50.8, 11.1, 3.6, 'Done', { next: true, anim: 'down', round: true }),
        spot('a2', 5.7, 60.7, 88.4, 5.0, 'In November', { anim: 'down' }),
      ],
    },
    a2: {
      src: 'images/s-chat_answer.webp', name: 'The answer', step: 1,
      alt: 'Answering: Where did my money go in November? You spent $3,733.11 in November, by category',
      fixed: [
        FIELD('f', 'Ask a follow-up: And October?', { next: true, anim: 'up' }),
        spot('pick', 59.2, 24.8, 29.5, 3.1, 'Change "in November"', { anim: 'up', round: true }), CLOSE,
      ],
    },
    f: {
      src: 'images/s-chat_follow.webp', name: 'A follow-up', step: 3,
      alt: 'And October? Answering: Where did my money go in October? You spent $4,351.04 in October, by category',
      fixed: [spot('ask', 76.6, 8.5, 10.0, 4.6, 'New conversation', { next: true, anim: 'fade', round: true }), CLOSE],
    },
  };
  const SCREEN_H = 2622 * 720 / 1206; // one screenful, at 720 wide
  const TAB_OF = { home: 'home', spending: 'spending', transactions: 'spending', recurring: 'spending', reports: 'spending', budget: 'budget', investments: 'investments', accounts: 'accounts' };

  // Home's own slow scroll, as before: rest at the top, glide down, rest, glide back.
  const CYCLE = 22000;
  const ease = (t) => (t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) ** 2 / 2);
  function autoOffset(ms) {
    const p = (ms % CYCLE) / CYCLE;
    if (p < 0.12) return 0;
    if (p < 0.46) return ease((p - 0.12) / 0.34);
    if (p < 0.6) return 1;
    if (p < 0.92) return 1 - ease((p - 0.6) / 0.32);
    return 0;
  }

  function button(s, cls, scale = 1) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'hs ' + cls + (s.tab ? ' tab' : '') + (s.round ? ' round' : '') + (s.quiet ? ' quiet' : '') + (s.next ? ' next' : '');
    b.style.cssText = `left:${s.x}%;top:${s.y * scale}%;width:${s.w}%;height:${s.h * scale}%`;
    b.setAttribute('aria-label', s.label);
    b._spot = s;
    return b;
  }

  function setup(root) {
    const start = root.dataset.start;
    const steps = root.dataset.steps ? [...document.querySelectorAll(root.dataset.steps + ' [data-step]')] : [];
    const tray = root.closest('.proto-wrap') || root;
    const live = document.createElement('span');
    live.className = 'vh';
    live.setAttribute('aria-live', 'polite');
    tray.appendChild(live);

    root.querySelectorAll(':scope > img').forEach((n) => n.remove());
    root.classList.add('live');
    let current = null;
    let layer = null;
    let returnTo = start;
    let userScrolled = false;
    let autoStart = performance.now();
    let inView = true;
    let pausedAt = 0; // set while a mouse rests on the phone, so Home's glide holds still to be read

    function build(name) {
      const sc = SCREENS[name];
      const el = document.createElement('div');
      el.className = 'layer';
      const scroller = document.createElement('div');
      scroller.className = 'pscroll' + (sc.tall ? ' tall' : '');
      const content = document.createElement('div');
      content.className = 'pcontent';
      const img = document.createElement('img');
      img.src = sc.src;
      img.alt = sc.alt;
      img.draggable = false;
      content.appendChild(img);
      (sc.content || []).forEach((s) => content.appendChild(button(s, 'in', sc.tall ? SCREEN_H / sc.tall : 1)));
      scroller.appendChild(content);
      el.appendChild(scroller);
      if (sc.tall) {
        const tab = TAB_OF[name];
        const bar = tab === 'home' ? 'images/s-tabbar.webp' : `images/s-tabbar-${tab}.webp`;
        for (const [src, cls] of [['images/s-statusbar.webp', 'sb'], [bar, 'tb']]) {
          const o = document.createElement('img');
          o.src = src; o.alt = ''; o.className = 'ov ' + cls;
          el.appendChild(o);
        }
      }
      sc.fixed.forEach((s) => {
        const b = button(s, 'fx');
        if (s.tab && s.go === TAB_OF[name]) b.setAttribute('aria-current', 'page');
        el.appendChild(b);
      });
      if (sc.tall) {
        const stop = () => { userScrolled = true; };
        scroller.addEventListener('wheel', stop, { passive: true });
        scroller.addEventListener('touchstart', stop, { passive: true });
        scroller.addEventListener('keydown', stop);
        scroller.tabIndex = -1;
      }
      el._scroller = scroller;
      return el;
    }

    function go(name, anim, byKeyboard, fromLabel) {
      if (name === '@close') name = returnTo;
      if (name === current) return;
      if (TAB_OF[name]) returnTo = name;
      const next = build(name);
      const old = layer;
      const motion = old && !reduced.matches ? anim || 'fade' : 'none';
      const under = motion === 'pop' || motion === 'down';
      if (old && under) root.insertBefore(next, old); else root.insertBefore(next, root.querySelector('.island'));
      layer = next;
      current = name;
      if (name === 'home') { autoStart = performance.now(); if (pausedAt) pausedAt = autoStart; }
      const T = 260;
      const opts = { duration: T, easing: 'cubic-bezier(.2,.8,.2,1)' };
      if (motion === 'none' || !old) old?.remove();
      else if (under) {
        const out = motion === 'pop' ? 'translateX(8%)' : 'translateY(7%)';
        old.style.pointerEvents = 'none';
        old.animate([{ opacity: 1, transform: 'none' }, { opacity: 0, transform: out }], { ...opts, fill: 'forwards' }).finished.then(() => old.remove());
      } else {
        const from = motion === 'push' ? 'translateX(8%)' : motion === 'up' ? 'translateY(7%)' : 'scale(.985)';
        old.style.pointerEvents = 'none';
        next.animate([{ opacity: 0, transform: from }, { opacity: 1, transform: 'none' }], opts).finished.then(() => old.remove());
      }
      const sc = SCREENS[name];
      root.dataset.screen = name;
      if (old) live.textContent = 'Showing ' + sc.name;
      steps.forEach((s) => s.classList.toggle('on', +s.dataset.step === sc.step));
      if (byKeyboard) {
        // A tab keeps focus on the tab bar; anything else lands on the next thing to tap.
        const same = [...next.querySelectorAll('.hs.tab')].find((b) => b.getAttribute('aria-label') === fromLabel);
        (same || next.querySelector('.hs.next') || next.querySelector('.hs:not(.quiet)'))?.focus({ preventScroll: true });
      }
    }

    root.addEventListener('click', (e) => {
      const b = e.target.closest('.hs');
      if (b) {
        go(b._spot.go, b._spot.anim, e.detail === 0, b._spot.tab ? b._spot.label : null);
        return;
      }
      // A tap on something that isn't wired up shows what is.
      root.classList.remove('reveal');
      void root.offsetWidth;
      root.classList.add('reveal');
      clearTimeout(root._t);
      root._t = setTimeout(() => root.classList.remove('reveal'), 1100);
    });

    steps.forEach((s) => s.addEventListener('click', () => {
      const name = Object.keys(SCREENS).find((k) => SCREENS[k].step === +s.dataset.step);
      go(name, 'fade');
    }));

    new IntersectionObserver(([e]) => { inView = e.isIntersecting; }).observe(root);

    root.addEventListener('pointerenter', (e) => { if (e.pointerType === 'mouse') pausedAt = performance.now(); });
    root.addEventListener('pointerleave', (e) => {
      if (e.pointerType !== 'mouse' || !pausedAt) return;
      autoStart += performance.now() - pausedAt; // pick the glide up where it stopped
      pausedAt = 0;
    });

    if (start === 'home') {
      const tick = (now) => {
        if (current === 'home' && !userScrolled && !pausedAt && inView && !reduced.matches && layer) {
          const sc = layer._scroller;
          sc.scrollTop = autoOffset(now - autoStart) * (sc.scrollHeight - sc.clientHeight);
        }
        requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    }

    go(start, 'none');

    // Fetch the other screens once the page has settled, so taps feel instant.
    const warm = () => Object.values(SCREENS).forEach((s) => { const i = new Image(); i.src = s.src; });
    if ('requestIdleCallback' in window) requestIdleCallback(warm, { timeout: 3000 }); else setTimeout(warm, 1500);
  }

  document.querySelectorAll('.proto').forEach(setup);
})();

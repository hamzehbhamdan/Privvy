// Arrow buttons for sideways rows of cards, standing in for the hidden scrollbar.
(() => {
  document.documentElement.classList.add('js');
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');

  document.querySelectorAll('.arrows').forEach((arrows) => {
    const row = document.getElementById(arrows.querySelector('[aria-controls]').getAttribute('aria-controls'));
    const [prev, next] = arrows.querySelectorAll('.arrow');

    // One press moves by as many whole cards as fit, at least one.
    const step = () => {
      const cards = row.children;
      if (cards.length < 2) return row.clientWidth;
      const pitch = cards[1].offsetLeft - cards[0].offsetLeft;
      return Math.max(1, Math.floor(row.clientWidth / pitch) - 1 || 1) * pitch;
    };
    const update = () => {
      const max = row.scrollWidth - row.clientWidth;
      arrows.classList.toggle('off', max <= 2);
      prev.disabled = row.scrollLeft <= 2;
      next.disabled = row.scrollLeft >= max - 2;
    };

    arrows.addEventListener('click', (e) => {
      const b = e.target.closest('.arrow');
      if (!b || b.disabled) return;
      row.scrollBy({ left: +b.dataset.dir * step(), behavior: reduced.matches ? 'auto' : 'smooth' });
    });
    row.addEventListener('scroll', update, { passive: true });
    addEventListener('resize', update);
    update();
  });
})();

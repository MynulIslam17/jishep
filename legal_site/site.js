// GPS Para El Cielo · scroll effects
(function () {
  var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // Twinkling stars in every .sky backdrop
  document.querySelectorAll('.stars').forEach(function (box) {
    var n = window.innerWidth < 700 ? 40 : 80;
    for (var i = 0; i < n; i++) {
      var s = document.createElement('i');
      var size = Math.random() < .15 ? 3 : (Math.random() < .5 ? 2 : 1);
      s.style.cssText = 'left:' + (Math.random() * 100) + '%;top:' + (Math.random() * 100) + '%;width:' + size + 'px;height:' + size +
        'px;--d:' + (2.5 + Math.random() * 4).toFixed(2) + 's;--delay:' + (-Math.random() * 5).toFixed(2) + 's';
      box.appendChild(s);
    }
  });

  // Header, progress bar, parallax, step line
  var header = document.querySelector('.site-header');
  var bar = document.querySelector('.progress');
  var parallax = [].slice.call(document.querySelectorAll('[data-speed]'));
  var steps = document.querySelector('.steps');
  var line = document.querySelector('.steps-box .line');
  var stepItems = steps ? [].slice.call(steps.querySelectorAll('li')) : [];
  var ticking = false;

  function onScroll() {
    var y = window.scrollY, h = document.documentElement.scrollHeight - window.innerHeight;
    if (header) header.classList.toggle('scrolled', y > 20);
    if (bar) bar.style.transform = 'scaleX(' + (h > 0 ? y / h : 0) + ')';
    if (!reduce) parallax.forEach(function (el) {
      el.style.transform = 'translate3d(0,' + (y * parseFloat(el.dataset.speed)).toFixed(1) + 'px,0)';
    });
    if (line) {
      var r = steps.getBoundingClientRect(), mid = window.innerHeight * .6;
      var p = Math.max(0, Math.min(1, (mid - r.top) / r.height));
      line.style.height = (p * (r.height - 20)) + 'px';
      stepItems.forEach(function (li) { li.classList.toggle('lit', li.getBoundingClientRect().top < mid); });
    }
    ticking = false;
  }
  window.addEventListener('scroll', function () {
    if (!ticking) { ticking = true; requestAnimationFrame(onScroll); }
  }, { passive: true });
  onScroll();

  // Mobile menu
  var btn = document.querySelector('.menu-btn'), nav = document.querySelector('.nav');
  if (btn && nav) btn.addEventListener('click', function () {
    var open = nav.classList.toggle('open');
    btn.setAttribute('aria-expanded', open);
  });

  // Inner pages: reveal headings, paragraphs and lists inside <main>
  if (document.body.classList.contains('page')) {
    document.querySelectorAll('main h2, main > p, main .doc > p, main ul, main ol, main .contact, main details, main table')
      .forEach(function (el) { el.classList.add('reveal'); });
  }

  // Staggered reveal on scroll
  document.querySelectorAll('[data-stagger]').forEach(function (group) {
    [].slice.call(group.children).forEach(function (c, i) {
      c.classList.add('reveal');
      c.style.setProperty('--rd', (i * 0.09).toFixed(2) + 's');
    });
  });
  var items = document.querySelectorAll('.reveal');
  if (reduce || !('IntersectionObserver' in window)) {
    items.forEach(function (el) { el.classList.add('in'); });
  } else {
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (e) {
        if (e.isIntersecting) { e.target.classList.add('in'); io.unobserve(e.target); }
      });
    }, { rootMargin: '0px 0px -8% 0px', threshold: 0.08 });
    items.forEach(function (el) { io.observe(el); });
  }

  // Spotlight follows the cursor on feature cards
  document.querySelectorAll('.feature').forEach(function (card) {
    card.addEventListener('pointermove', function (e) {
      var r = card.getBoundingClientRect();
      card.style.setProperty('--mx', (e.clientX - r.left) + 'px');
      card.style.setProperty('--my', (e.clientY - r.top) + 'px');
    });
  });
})();

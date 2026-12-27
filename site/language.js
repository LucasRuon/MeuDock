// Chooses the language of the page and swaps texts and captures. English is what the HTML holds.
(function () {
  'use strict';

  const SUPPORTED = ['en', 'pt'];
  const STORE = 'meudock-language';
  const portuguese = window.MeuDockPT || {};
  const english = {};

  // `?lang=`, then the saved choice, then the first browser language that is English or Portuguese.
  function choose(search, saved, languages) {
    const asked = new URLSearchParams(search).get('lang');
    if (SUPPORTED.includes(asked)) return asked;
    if (SUPPORTED.includes(saved)) return saved;
    for (const tag of languages || []) {
      const primary = String(tag).toLowerCase().split('-')[0];
      if (SUPPORTED.includes(primary)) return primary;
    }
    return 'en';
  }

  // Storage can be blocked; the page works without it.
  function saved() {
    try { return window.localStorage.getItem(STORE); } catch (error) { return null; }
  }

  function save(language) {
    try { window.localStorage.setItem(STORE, language); } catch (error) { /* The choice lasts for this visit. */ }
  }

  // "aria-label:key;alt:other" gives [["aria-label", "key"], ["alt", "other"]].
  function attributes(element) {
    return element.dataset.i18nAttr.split(';').map((pair) => pair.split(':'));
  }

  function collect() {
    document.querySelectorAll('[data-i18n]').forEach((element) => {
      const key = element.dataset.i18n;
      if (!(key in english)) english[key] = element.textContent;
    });
    document.querySelectorAll('[data-i18n-attr]').forEach((element) => {
      for (const [name, key] of attributes(element)) {
        if (!(key in english)) english[key] = element.getAttribute(name);
      }
    });
    document.querySelectorAll('img[data-src-pt]').forEach((image) => {
      image.dataset.srcEn = image.getAttribute('src');
    });
  }

  let current = 'en';

  function text(key) {
    return current === 'pt' && key in portuguese ? portuguese[key] : english[key];
  }

  function apply(language) {
    current = language;
    // The reader stays where they are: texts above may change height.
    const top = window.scrollY;
    document.documentElement.lang = language === 'pt' ? 'pt-BR' : 'en';
    document.querySelectorAll('[data-i18n]').forEach((element) => {
      element.textContent = text(element.dataset.i18n);
    });
    document.querySelectorAll('[data-i18n-attr]').forEach((element) => {
      for (const [name, key] of attributes(element)) element.setAttribute(name, text(key));
    });
    document.querySelectorAll('img[data-src-pt]').forEach((image) => {
      image.setAttribute('src', language === 'pt' ? image.dataset.srcPt : image.dataset.srcEn);
    });
    document.querySelectorAll('[data-lang]').forEach((button) => {
      button.setAttribute('aria-pressed', String(button.dataset.lang === language));
    });
    document.dispatchEvent(new CustomEvent('site-language'));
    window.scrollTo({ top, behavior: 'instant' });
  }

  document.documentElement.classList.add('js');
  collect();
  document.querySelectorAll('[data-lang]').forEach((button) => {
    button.addEventListener('click', () => {
      save(button.dataset.lang);
      apply(button.dataset.lang);
    });
  });
  apply(choose(window.location.search, saved(), navigator.languages || [navigator.language]));

  window.MeuDockLanguage = Object.freeze({ choose });
}());

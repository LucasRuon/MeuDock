function estado(run) {
  if (run.status !== 'completed') return { cor: 'var(--md-running)', texto: 'rodando' };
  if (run.conclusion === 'success') return { cor: 'var(--md-success)', texto: 'passou' };
  if (run.conclusion === 'skipped' || run.conclusion === 'cancelled') return { cor: 'var(--md-text-secondary)', texto: 'pulada' };
  return { cor: 'var(--md-failure)', texto: 'falhou' };
}
function criar(tag, texto, classe) {
  const elemento = document.createElement(tag);
  elemento.textContent = texto ?? '';
  if (classe) elemento.className = classe;
  return elemento;
}

function state(run) {
  if (run.status !== 'completed') return { color: 'var(--md-running)', text: 'running' };
  if (run.conclusion === 'success') return { color: 'var(--md-success)', text: 'passed' };
  if (run.conclusion === 'skipped' || run.conclusion === 'cancelled') return { color: 'var(--md-text-secondary)', text: 'skipped' };
  return { color: 'var(--md-failure)', text: 'failed' };
}
function create(tag, text, className) {
  const element = document.createElement(tag);
  element.textContent = text ?? '';
  if (className) element.className = className;
  return element;
}

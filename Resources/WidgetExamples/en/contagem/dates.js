// The dates live in dates.json. After editing it, MeuDock asks for your permission again.
async function upcomingDates() {
  const list = await (await fetch('dates.json')).json();
  return list
    .map((item) => ({ name: String(item.name), when: new Date(item.date) }))
    .filter((item) => item.when > Date.now())
    .sort((a, b) => a.when - b.when)
    .map((item) => ({ ...item, days: Math.ceil((item.when - Date.now()) / 86400000) }));
}
const dayLabel = (days) => (days === 1 ? 'day' : 'days');

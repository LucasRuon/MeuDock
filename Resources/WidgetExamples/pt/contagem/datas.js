// As datas ficam em datas.json. Depois de editar, o MeuDock pede a sua permissão de novo.
async function proximasDatas() {
  const lista = await (await fetch('datas.json')).json();
  return lista
    .map((item) => ({ nome: String(item.nome), quando: new Date(item.data) }))
    .filter((item) => item.quando > Date.now())
    .sort((a, b) => a.quando - b.quando)
    .map((item) => ({ ...item, dias: Math.ceil((item.quando - Date.now()) / 86400000) }));
}
const rotuloDias = (dias) => (dias === 1 ? 'dia' : 'dias');

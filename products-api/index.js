const http = require('node:http');
const { createStore } = require('./store');

const store = createStore();

const send = (res, code, body) => {
  res.writeHead(code, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(body));
};

const readBody = (req) => new Promise((resolve) => {
  let data = '';
  req.on('data', (c) => (data += c));
  req.on('end', () => { try { resolve(JSON.parse(data || '{}')); } catch { resolve({}); } });
});

async function handle(req, res) {
  const [, resource, rawId] = req.url.split('?')[0].split('/');

  if (resource === 'health' && req.method === 'GET') {
    return send(res, 200, { status: 'ok', service: 'products-api', db_engine: process.env.DB_ENGINE || 'sqlite' });
  }
  if (resource !== 'products') return send(res, 404, { error: 'ruta no encontrada' });

  if (!rawId && req.method === 'GET') return send(res, 200, await store.list());

  if (!rawId && req.method === 'POST') {
    const b = await readBody(req);
    if (!b.name || b.price === undefined) return send(res, 400, { error: 'name y price son obligatorios' });
    const created = await store.create({
      name: b.name, price: Number(b.price), description: b.description ?? null, stock: Number(b.stock ?? 0),
    });
    return send(res, 201, created);
  }

  const id = Number(rawId);
  const p = Number.isInteger(id) && id > 0 ? await store.get(id) : null;
  if (!p) return send(res, 404, { error: 'no encontrado' });

  if (req.method === 'GET') return send(res, 200, p);

  if (req.method === 'PUT') {
    const b = { ...p, ...(await readBody(req)) };
    return send(res, 200, await store.update(id, b));
  }

  if (req.method === 'DELETE') {
    await store.remove(id);
    return send(res, 200, { message: 'producto eliminado' });
  }

  send(res, 405, { error: 'metodo no permitido' });
}

http.createServer((req, res) => {
  handle(req, res).catch((e) => {
    console.error(e);
    send(res, 500, { error: e.message });
  });
}).listen(8003, () => console.log('Products API en puerto 8003'));

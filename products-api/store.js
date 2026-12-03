// Capa de datos de Products API.
// Una sola API, dos motores elegidos con DB_ENGINE:
//   - sqlite   (por defecto, entorno local)
//   - dynamodb (AWS, tabla indicada en DYNAMODB_TABLE)

const FIELDS = ['name', 'price', 'description', 'stock'];

function sqliteStore(path) {
  const { DatabaseSync } = require('node:sqlite');
  const db = new DatabaseSync(path);
  db.exec(`CREATE TABLE IF NOT EXISTS products (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    price REAL NOT NULL,
    description TEXT,
    stock INTEGER NOT NULL DEFAULT 0)`);
  const get = (id) => db.prepare('SELECT * FROM products WHERE id = ?').get(id) || null;

  return {
    list: async () => db.prepare('SELECT * FROM products ORDER BY id').all(),
    get: async (id) => get(id),
    create: async (p) => {
      const r = db.prepare('INSERT INTO products (name, price, description, stock) VALUES (?, ?, ?, ?)')
        .run(p.name, p.price, p.description, p.stock);
      return get(r.lastInsertRowid);
    },
    update: async (id, p) => {
      db.prepare('UPDATE products SET name = ?, price = ?, description = ?, stock = ? WHERE id = ?')
        .run(p.name, p.price, p.description, p.stock, id);
      return get(id);
    },
    remove: async (id) => db.prepare('DELETE FROM products WHERE id = ?').run(id).changes > 0,
  };
}

// Clave de particion numerica "id". El item id=0 es un contador atomico que genera los ids.
function dynamoStore(table, endpoint) {
  const { DynamoDBClient } = require('@aws-sdk/client-dynamodb');
  const {
    DynamoDBDocumentClient, GetCommand, PutCommand, UpdateCommand, DeleteCommand, ScanCommand,
  } = require('@aws-sdk/lib-dynamodb');
  const doc = DynamoDBDocumentClient.from(new DynamoDBClient(endpoint ? { endpoint } : {}), {
    marshallOptions: { removeUndefinedValues: true },
  });

  const nextId = async () => {
    const r = await doc.send(new UpdateCommand({
      TableName: table, Key: { id: 0 }, UpdateExpression: 'ADD seq :one',
      ExpressionAttributeValues: { ':one': 1 }, ReturnValues: 'UPDATED_NEW',
    }));
    return Number(r.Attributes.seq);
  };
  const toItem = (id, p) => ({ id, ...Object.fromEntries(FIELDS.map((f) => [f, p[f] ?? null])) });
  const get = async (id) => {
    if (!(id > 0)) return null;
    const r = await doc.send(new GetCommand({ TableName: table, Key: { id } }));
    return r.Item || null;
  };

  return {
    list: async () => {
      const items = [];
      let ExclusiveStartKey;
      do {
        const r = await doc.send(new ScanCommand({
          TableName: table, FilterExpression: 'id > :zero',
          ExpressionAttributeValues: { ':zero': 0 }, ExclusiveStartKey,
        }));
        items.push(...r.Items);
        ExclusiveStartKey = r.LastEvaluatedKey;
      } while (ExclusiveStartKey);
      return items.sort((a, b) => a.id - b.id);
    },
    get,
    create: async (p) => {
      const item = toItem(await nextId(), p);
      await doc.send(new PutCommand({ TableName: table, Item: item }));
      return item;
    },
    update: async (id, p) => {
      const item = toItem(id, p);
      await doc.send(new PutCommand({ TableName: table, Item: item }));
      return item;
    },
    remove: async (id) => {
      if (!(id > 0)) return false;
      const r = await doc.send(new DeleteCommand({ TableName: table, Key: { id }, ReturnValues: 'ALL_OLD' }));
      return Boolean(r.Attributes);
    },
  };
}

function createStore() {
  if ((process.env.DB_ENGINE || 'sqlite').toLowerCase() === 'dynamodb') {
    console.log(`[products-api] motor de datos: DynamoDB (tabla ${process.env.DYNAMODB_TABLE})`);
    return dynamoStore(process.env.DYNAMODB_TABLE, process.env.DYNAMODB_ENDPOINT);
  }
  const path = process.env.DB_PATH || '/data/products.db';
  console.log(`[products-api] motor de datos: SQLite (${path})`);
  return sqliteStore(path);
}

module.exports = { createStore };

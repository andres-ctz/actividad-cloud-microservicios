"""Capa de datos de Users API.

La misma API funciona con dos motores, elegidos con la variable de entorno DB_ENGINE:
  - sqlite   (por defecto, entorno local con Docker Compose)
  - dynamodb (AWS: tabla indicada en DYNAMODB_TABLE)
"""
import os
import sqlite3


class DuplicateEmail(Exception):
    pass


def _public(item):
    return None if item is None else {"id": int(item["id"]), "name": item["name"], "email": item["email"]}


class SQLiteStore:
    def __init__(self, path):
        self.path = path
        with self._db() as c:
            c.execute("""CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                email TEXT NOT NULL UNIQUE,
                password TEXT NOT NULL)""")

    def _db(self):
        conn = sqlite3.connect(self.path)
        conn.row_factory = sqlite3.Row
        return conn

    def _get(self, c, uid):
        return c.execute("SELECT * FROM users WHERE id=?", (uid,)).fetchone()

    def create(self, name, email, password):
        with self._db() as c:
            try:
                cur = c.execute("INSERT INTO users (name, email, password) VALUES (?, ?, ?)", (name, email, password))
            except sqlite3.IntegrityError:
                raise DuplicateEmail()
            return _public(self._get(c, cur.lastrowid))

    def list(self):
        with self._db() as c:
            return [_public(r) for r in c.execute("SELECT * FROM users ORDER BY id")]

    def get(self, uid):
        with self._db() as c:
            return _public(self._get(c, uid))

    def validate(self, email, password):
        with self._db() as c:
            r = c.execute("SELECT * FROM users WHERE email=? AND password=?", (email, password)).fetchone()
        return _public(r)

    def update(self, uid, data):
        with self._db() as c:
            r = self._get(c, uid)
            if not r:
                return None
            try:
                c.execute("UPDATE users SET name=?, email=?, password=? WHERE id=?",
                          (data.get("name", r["name"]), data.get("email", r["email"]),
                           data.get("password", r["password"]), uid))
            except sqlite3.IntegrityError:
                raise DuplicateEmail()
            return _public(self._get(c, uid))

    def delete(self, uid):
        with self._db() as c:
            return c.execute("DELETE FROM users WHERE id=?", (uid,)).rowcount > 0


class DynamoStore:
    """Tabla con clave de partición numérica `id`.
    El item id=0 es un contador atómico que genera los ids (igual que AUTOINCREMENT)."""

    def __init__(self, table, endpoint=None):
        import boto3
        from boto3.dynamodb.conditions import Attr
        self.Attr = Attr
        # boto3 solo lee AWS_DEFAULT_REGION; se pasa AWS_REGION de forma explícita
        region = os.getenv("AWS_REGION") or os.getenv("AWS_DEFAULT_REGION")
        self.t = boto3.resource("dynamodb", region_name=region, endpoint_url=endpoint or None).Table(table)

    def _next_id(self):
        r = self.t.update_item(Key={"id": 0}, UpdateExpression="ADD seq :one",
                               ExpressionAttributeValues={":one": 1}, ReturnValues="UPDATED_NEW")
        return int(r["Attributes"]["seq"])

    def _scan(self, cond):
        items, kwargs = [], {"FilterExpression": self.Attr("id").gt(0) & cond if cond is not None else self.Attr("id").gt(0)}
        while True:
            page = self.t.scan(**kwargs)
            items += page.get("Items", [])
            if "LastEvaluatedKey" not in page:
                return sorted(items, key=lambda i: int(i["id"]))
            kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]

    def _email_taken(self, email, except_id=None):
        return any(int(i["id"]) != except_id for i in self._scan(self.Attr("email").eq(email)))

    def create(self, name, email, password):
        if self._email_taken(email):
            raise DuplicateEmail()
        item = {"id": self._next_id(), "name": name, "email": email, "password": password}
        self.t.put_item(Item=item)
        return _public(item)

    def list(self):
        return [_public(i) for i in self._scan(None)]

    def get(self, uid):
        if uid <= 0:
            return None
        return _public(self.t.get_item(Key={"id": uid}).get("Item"))

    def validate(self, email, password):
        found = self._scan(self.Attr("email").eq(email) & self.Attr("password").eq(password))
        return _public(found[0]) if found else None

    def update(self, uid, data):
        current = self.t.get_item(Key={"id": uid}).get("Item") if uid > 0 else None
        if not current:
            return None
        if "email" in data and data["email"] != current["email"] and self._email_taken(data["email"], uid):
            raise DuplicateEmail()
        item = {**current, **{k: data[k] for k in ("name", "email", "password") if k in data}}
        self.t.put_item(Item=item)
        return _public(item)

    def delete(self, uid):
        if uid <= 0:
            return False
        r = self.t.delete_item(Key={"id": uid}, ReturnValues="ALL_OLD")
        return "Attributes" in r


def get_store():
    engine = os.getenv("DB_ENGINE", "sqlite").lower()
    if engine == "dynamodb":
        print(f"[users-api] motor de datos: DynamoDB (tabla {os.environ['DYNAMODB_TABLE']})", flush=True)
        return DynamoStore(os.environ["DYNAMODB_TABLE"], os.getenv("DYNAMODB_ENDPOINT"))
    path = os.getenv("DB_PATH", "/data/users.db")
    print(f"[users-api] motor de datos: SQLite ({path})", flush=True)
    return SQLiteStore(path)

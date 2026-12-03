import os
from flask import Flask, request, jsonify
from storage import get_store, DuplicateEmail

app = Flask(__name__)
store = get_store()


@app.get("/health")
def health():
    return jsonify(status="ok", service="users-api", db_engine=os.getenv("DB_ENGINE", "sqlite"))


@app.post("/users")
def create():
    d = request.get_json(force=True, silent=True) or {}
    if not all(k in d for k in ("name", "email", "password")):
        return jsonify(error="name, email y password son obligatorios"), 400
    try:
        return jsonify(store.create(d["name"], d["email"], d["password"])), 201
    except DuplicateEmail:
        return jsonify(error="email ya registrado"), 409


@app.post("/users/validate")
def validate():
    d = request.get_json(force=True, silent=True) or {}
    user = store.validate(d.get("email"), d.get("password"))
    return jsonify(valid=bool(user), user=user)


@app.get("/users")
def list_all():
    return jsonify(store.list())


@app.get("/users/<int:uid>")
def get_one(uid):
    user = store.get(uid)
    return jsonify(user) if user else (jsonify(error="no encontrado"), 404)


@app.put("/users/<int:uid>")
def update(uid):
    d = request.get_json(force=True, silent=True) or {}
    try:
        user = store.update(uid, d)
    except DuplicateEmail:
        return jsonify(error="email ya registrado"), 409
    return jsonify(user) if user else (jsonify(error="no encontrado"), 404)


@app.delete("/users/<int:uid>")
def delete(uid):
    return jsonify(message="usuario eliminado") if store.delete(uid) else (jsonify(error="no encontrado"), 404)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8000)

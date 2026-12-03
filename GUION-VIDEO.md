# Guion del video demostrativo (≈ 10-12 min)

Cada bloque cubre un punto de la entrega. Ten abiertas la terminal y la consola de AWS (región us-east-1).
Antes de grabar: ejecuta `01` a `04` una vez para no esperar builds en cámara, o graba los builds y acelera esa parte en la edición.

## 1. Ejecución local con Docker Compose (≈ 2 min)
```bash
docker compose up -d --build
docker compose ps                         # 4 contenedores Up
docker volume ls                          # 4 volúmenes
curl localhost:8000/health                # "db_engine": "sqlite"
curl -X POST localhost:8000/users -H "Content-Type: application/json" -d '{"name":"Ana","email":"ana@mail.com","password":"123"}'
curl -X POST localhost:8003/products -H "Content-Type: application/json" -d '{"name":"Mouse","price":25.5,"stock":10}'
curl -X POST localhost:8001/login -H "Content-Type: application/json" -d '{"email":"ana@mail.com","password":"123"}'
curl -X POST localhost:8002/orders -H "Content-Type: application/json" -d '{"user_id":1,"product_id":1,"quantity":3}'
docker compose down && docker compose up -d && curl localhost:8000/users   # persistencia local
```
Explica brevemente: el mismo código usa SQLite aquí y DynamoDB en AWS según `DB_ENGINE` (mostrar `users-api/storage.py` → `get_store()`).

## 2. Publicación en Amazon ECR (≈ 1.5 min)
```bash
./aws/01-ecr.sh
```
Consola: **ECR → Repositories**: 4 repositorios, cada uno con la imagen `latest`.

## 3. Configuración de DynamoDB (≈ 1 min)
```bash
./aws/02-dynamodb.sh
./aws/03-iam.sh
```
Consola: **DynamoDB → Tables**: `users_table`, `auth_table`, `orders_table`, `products_table`, clave de partición `id`.
Mostrar `aws/iam/dynamodb-table-policy.json` (cada rol solo accede a su tabla).

## 4. Despliegue en ECS con Fargate (≈ 2 min)
```bash
./aws/04-ecs.sh
```
Consola: **ECS → Clusters → microservicios-cluster**:
- Pestaña *Services*: 4 servicios, tipo FARGATE, 1/1 tareas.
- Abrir una *Task definition*: imagen de ECR, puerto, variables `DB_ENGINE=dynamodb` y `DYNAMODB_TABLE`.
- *Configuration → Networking*: grupo de seguridad con puertos 8000-8003 abiertos.

## 5. Pruebas de las APIs desplegadas y datos en DynamoDB (≈ 2.5 min)
```bash
./aws/05-endpoints.sh     # IP pública de cada API
./aws/06-test.sh          # CRUD completo + login + pedido + scan de las 4 tablas
```
Consola: **DynamoDB → users_table → Explore table items**: se ven los registros creados.
También puedes abrir en el navegador `http://<ip>:8000/users`.

## 6. Persistencia tras reemplazar las tareas (≈ 2 min)
```bash
./aws/07-restart.sh
```
Mostrar que los IDs de tarea y las IPs cambian, pero los usuarios, productos, pedidos y logins siguen ahí.
Consola: ECS → servicio → *Tasks*: tarea anterior *Stopped*, tarea nueva *Running*.

## 7. Logs en CloudWatch (≈ 1 min)
```bash
./aws/08-logs.sh users-api
```
Consola: **CloudWatch → Log groups → /ecs/orders-api**: aparece `motor de datos: DynamoDB (tabla orders_table)`.

## 8. Cierre
```bash
./aws/99-cleanup.sh
```
(Ejecútalo después de grabar para no generar costos.)

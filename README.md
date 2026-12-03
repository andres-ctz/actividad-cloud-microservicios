# Microservicios multilenguaje: de Docker Compose + SQLite a AWS ECS Fargate + DynamoDB

Cuatro APIs independientes en Python, Java, Go y JavaScript.

- **Local:** Docker Compose, cada API con su propia base **SQLite** en un volumen.
- **AWS:** imágenes en **Amazon ECR**, servicios en **Amazon ECS con AWS Fargate**, cada API con su propia tabla **Amazon DynamoDB**, logs en **CloudWatch**.

El código de cada API es **uno solo**. El motor de base de datos se elige con la variable de entorno `DB_ENGINE`.

| API          | Lenguaje             | Puerto | Local (SQLite) | AWS (DynamoDB)   |
|--------------|----------------------|--------|----------------|------------------|
| Users API    | Python (Flask)       | 8000   | users.db       | `users_table`    |
| Auth API     | Java 21 (HttpServer) | 8001   | auth.db        | `auth_table`     |
| Orders API   | Go (net/http)        | 8002   | orders.db      | `orders_table`   |
| Products API | JavaScript (Node 24) | 8003   | products.db    | `products_table` |

## Arquitectura

```
                         LOCAL (docker compose)                      AWS (us-east-1)
                 ┌──────────────────────────────┐    ┌──────────────────────────────────────────────┐
 curl :8000 ───▶ │ users-api    ── users.db    │    │ ECS Cluster "microservicios-cluster" (Fargate)│
 curl :8001 ───▶ │ auth-api     ── auth.db     │    │                                              │
 curl :8002 ───▶ │ orders-api   ── orders.db   │    │  users-api    task ──▶ DynamoDB users_table   │
 curl :8003 ───▶ │ products-api ── products.db │    │  auth-api     task ──▶ DynamoDB auth_table    │
                 │  (4 volúmenes Docker)        │    │  orders-api   task ──▶ DynamoDB orders_table  │
                 └──────────────────────────────┘    │  products-api task ──▶ DynamoDB products_table│
                                                     │                                              │
           docker build ─▶ docker push ─▶ ECR ──────▶│  IP pública por tarea + SG puertos 8000-8003 │
                                                     │  Service Connect: http://users-api:8000 ...  │
                                                     │  Logs: CloudWatch /ecs/<servicio>            │
                                                     └──────────────────────────────────────────────┘
```

### Comunicación entre servicios

```
Auth API   ──POST /users/validate──▶ Users API
Orders API ──GET  /users/{id}──────▶ Users API
Orders API ──GET  /products/{id}───▶ Products API
```

- **Local:** se usa el DNS interno de Docker (`http://users-api:8000`).
- **AWS:** se usa **ECS Service Connect** con el namespace `microservicios`. Cada servicio se publica con el mismo nombre que en Compose, así que las URLs (`USERS_API_URL`, `PRODUCTS_API_URL`) son idénticas en ambos entornos y siguen funcionando aunque las tareas cambien de IP.

Cada servicio accede **solo a su propia base de datos**. Los datos de otro servicio se obtienen únicamente por HTTP.

### Una sola implementación, dos motores

Cada API tiene una capa de datos con dos adaptadores. Al arrancar, la API elige uno según `DB_ENGINE`:

| Variable            | Local (Compose)      | AWS (task definition)      |
|---------------------|----------------------|----------------------------|
| `DB_ENGINE`         | `sqlite` (defecto)   | `dynamodb`                 |
| `DB_PATH`           | `/data/<api>.db`     | no se usa                  |
| `DYNAMODB_TABLE`    | no se usa            | `users_table`, ...         |
| `AWS_REGION`        | no se usa            | `us-east-1`                |
| `DYNAMODB_ENDPOINT` | solo DynamoDB Local  | vacío (endpoint real)      |

| API      | Capa de datos                                   |
|----------|-------------------------------------------------|
| Users    | `users-api/storage.py` (sqlite3 / boto3)        |
| Auth     | `auth-api/src/main/java/auth/LoginLogStore.java` (JDBC / AWS SDK v2) |
| Orders   | `orders-api/store.go` (database/sql / aws-sdk-go-v2) |
| Products | `products-api/store.js` (node:sqlite / @aws-sdk/lib-dynamodb) |

**Modelo en DynamoDB.** Cada tabla usa la clave de partición `id` (Number) y pago por solicitud. Para conservar los ids numéricos autoincrementales de SQLite (Orders usa `user_id` y `product_id`), el item `id = 0` de cada tabla funciona como contador atómico (`UpdateItem ADD seq 1`). Las consultas lo excluyen con `id > 0`.

| Tabla            | Atributos |
|------------------|-----------|
| `users_table`    | `id, name, email, password` |
| `auth_table`     | `id, email, success, created_at` |
| `orders_table`   | `id, user_id, product_id, quantity, total, status, created_at` |
| `products_table` | `id, name, price, description, stock` |

## Estructura

```
.
├── docker-compose.yml                  # local: 4 APIs + 4 volúmenes SQLite
├── docker-compose.dynamodb-local.yml   # opcional: probar el modo DynamoDB sin AWS
├── users-api/     app.py, storage.py, requirements.txt, Dockerfile
├── auth-api/      src/main/java/auth/{Main,LoginLogStore}.java, pom.xml, Dockerfile
├── orders-api/    main.go, store.go, go.mod, go.sum, Dockerfile
├── products-api/  index.js, store.js, package.json, Dockerfile
└── aws/
    ├── config.sh                 # región, nombres, utilidades comunes
    ├── 01-ecr.sh                 # repos ECR + build/tag/push de las 4 imágenes
    ├── 02-dynamodb.sh            # 4 tablas DynamoDB
    ├── 03-iam.sh                 # roles IAM (LabRole en AWS Academy)
    ├── 04-ecs.sh                 # logs, cluster, red, task definitions, 4 servicios Fargate
    ├── 05-endpoints.sh           # estado de los servicios + IP pública de cada API
    ├── 06-test.sh                # pruebas CRUD + consulta directa a DynamoDB
    ├── 07-restart.sh             # reemplaza las tareas y comprueba la persistencia
    ├── 08-logs.sh                # logs de CloudWatch
    ├── 99-cleanup.sh             # elimina todos los recursos
    ├── task-definitions/*.json   # una definición de tarea por microservicio
    └── iam/*.json                # políticas IAM (confianza + acceso a una sola tabla)
```

---

## Parte 1. Ejecución local (SQLite)

```bash
docker compose up -d --build   # construir y levantar
docker compose ps              # estado de los contenedores
docker compose logs -f         # logs
docker compose down            # detener (los volúmenes se conservan)
docker compose down -v         # eliminar también los volúmenes (borra los datos)
```

Prueba de persistencia local:

```bash
curl -X POST localhost:8000/users -H "Content-Type: application/json" -d '{"name":"Luis","email":"luis@mail.com","password":"abc"}'
docker compose down && docker compose up -d
curl localhost:8000/users                # el usuario sigue existiendo
docker volume ls                         # users-data, auth-data, orders-data, products-data
docker compose exec users-api ls /data   # users.db
```

### (Opcional) Probar el modo DynamoDB localmente

Levanta las mismas APIs apuntando a **DynamoDB Local**. Solo cambian las variables de entorno, no el código:

```bash
docker compose -f docker-compose.yml -f docker-compose.dynamodb-local.yml up -d --build
curl localhost:8000/health    # "db_engine": "dynamodb"
docker compose -f docker-compose.yml -f docker-compose.dynamodb-local.yml down
```

---

## Despliegue en AWS

### Requisitos

- Docker y **AWS CLI v2** configurado (`aws sts get-caller-identity` debe funcionar).
- **Cuenta de AWS propia:** crea un usuario IAM con acceso por CLI (`aws configure`) o usa `aws login` / IAM Identity Center. Necesita permisos sobre ECR, ECS, DynamoDB, IAM (crear roles), EC2 (grupos de seguridad), CloudWatch Logs y Cloud Map (`servicediscovery`). Para una cuenta de práctica basta con `AdministratorAccess`.
- **AWS Academy Learner Lab:** en *AWS Details* copia las credenciales a `~/.aws/credentials`. Caducan a las 4 horas: si un script falla con `ExpiredToken`, cópialas de nuevo.
- **Costo aproximado:** 4 tareas Fargate (0.5 vCPU / 1 GB) ≈ 0.10 USD por hora en total. DynamoDB bajo demanda, ECR y CloudWatch cuestan centavos en esta actividad. Ejecuta `./aws/99-cleanup.sh` al terminar.
- Región por defecto: `us-east-1`. Para cambiarla: `export AWS_REGION=us-west-2`.

Ejecuta todo desde la raíz del repositorio:

### Parte 2. Imágenes en Amazon ECR

```bash
./aws/01-ecr.sh
```

El script:

1. Autentica Docker en ECR (`aws ecr get-login-password | docker login`).
2. Crea un repositorio por microservicio.
3. Construye, etiqueta y sube las 4 imágenes.
4. Lista las imágenes publicadas.

### Parte 4. Tablas DynamoDB (Opción B)

```bash
./aws/02-dynamodb.sh
```

### Permisos IAM

```bash
./aws/03-iam.sh
```

- **AWS Academy:** no permite crear roles, así que se usa `LabRole` como rol de ejecución y de tarea.
- **Cuenta propia:** se crean estos roles:
  - `microservicios-ecs-execution-role`, que descarga las imágenes de ECR y escribe en CloudWatch.
  - Un rol de tarea por servicio (`users-api-task-role`, ...). Cada uno tiene la política `aws/iam/dynamodb-table-policy.json` limitada **solo a su tabla**. Así, la Users API no puede leer `orders_table`, por ejemplo.

### Parte 3. ECS + Fargate

```bash
./aws/04-ecs.sh
```

El script:

- Crea los grupos de logs `/ecs/<servicio>` en CloudWatch (retención de 7 días).
- Crea el clúster `microservicios-cluster` con el namespace de Service Connect `microservicios`.
- Usa la VPC por defecto con subredes públicas y crea el grupo de seguridad `microservicios-sg`, que abre los puertos **8000-8003** para el acceso externo.
- Registra las 4 definiciones de tarea de `aws/task-definitions/`. Cada una usa Fargate y `awsvpc`, toma su imagen de ECR y tiene sus propias variables de entorno (`DB_ENGINE=dynamodb`, `DYNAMODB_TABLE`, ...) y su configuración de logs `awslogs`.
- Crea los **4 servicios** Fargate con IP pública y Service Connect.
- Espera a que estén estables y muestra la URL de cada API.

### Parte 5. Validación

```bash
./aws/05-endpoints.sh   # servicios RUNNING en Fargate + URL pública de cada API
./aws/06-test.sh        # CRUD de las 4 APIs, login, pedido y datos guardados en DynamoDB
./aws/07-restart.sh     # reemplaza las 4 tareas: IPs nuevas, mismos datos
./aws/08-logs.sh        # logs en CloudWatch (o: ./aws/08-logs.sh orders-api -f)
```

Para probar manualmente, toma las IPs que muestra `05-endpoints.sh`:

```bash
source aws/.state/endpoints.env
curl $URL_users/users
curl -X POST $URL_products/products -H "Content-Type: application/json" -d '{"name":"Teclado","price":40,"stock":5}'
curl -X POST $URL_auth/login -H "Content-Type: application/json" -d '{"email":"ana@mail.com","password":"123"}'
curl $URL_auth/logins
aws dynamodb scan --table-name users_table
```

### Limpieza (obligatorio al terminar)

```bash
./aws/99-cleanup.sh
```

---

### Problemas frecuentes

| Síntoma | Causa y solución |
|---------|------------------|
| `ExpiredToken` / `InvalidClientTokenId` | Caducaron las credenciales del Learner Lab: cópialas de nuevo a `~/.aws/credentials`. |
| La tarea se detiene con `CannotPullContainerError` | La imagen no está en ECR o la tarea no tiene IP pública: revisa `01-ecr.sh` y que la subred sea pública. |
| `AccessDeniedException` de DynamoDB en los logs | El rol de tarea no tiene permiso sobre esa tabla: revisa `03-iam.sh` y el `taskRoleArn` de la definición de tarea. |
| Orders/Auth responden "el usuario no existe" o 503 | Service Connect aún no registra Users/Products. Espera 1 o 2 minutos después de `services-stable` y repite. |
| `curl` se queda esperando | Falta abrir el puerto en el grupo de seguridad `microservicios-sg`, o la IP cambió: ejecuta `05-endpoints.sh`. |
| Build de Docker en Mac M1/M2 | Los scripts ya fuerzan `--platform linux/amd64`, que es la arquitectura de las task definitions. |

## Endpoints

Todas las APIs exponen `GET /health`, que devuelve el motor de datos en uso (`db_engine`).

### Users API – :8000

```bash
curl -X POST localhost:8000/users -H "Content-Type: application/json" -d '{"name":"Ana","email":"ana@mail.com","password":"123"}'
curl localhost:8000/users
curl localhost:8000/users/1
curl -X PUT localhost:8000/users/1 -H "Content-Type: application/json" -d '{"name":"Ana Maria"}'
curl -X POST localhost:8000/users/validate -H "Content-Type: application/json" -d '{"email":"ana@mail.com","password":"123"}'   # usado por Auth API
curl -X DELETE localhost:8000/users/1
```

### Auth API – :8001

```bash
curl -X POST localhost:8001/login -H "Content-Type: application/json" -d '{"email":"ana@mail.com","password":"123"}'   # 200 valid: true
curl -X POST localhost:8001/login -H "Content-Type: application/json" -d '{"email":"ana@mail.com","password":"otra"}'  # 401 valid: false
curl localhost:8001/logins     # historial de intentos guardado en auth.db / auth_table
```

### Orders API – :8002

```bash
curl -X POST localhost:8002/orders -H "Content-Type: application/json" -d '{"user_id":1,"product_id":1,"quantity":3}'   # total = precio * cantidad
curl localhost:8002/orders
curl localhost:8002/orders/1
curl -X PUT localhost:8002/orders/1 -H "Content-Type: application/json" -d '{"status":"enviado"}'
curl -X DELETE localhost:8002/orders/1
```

### Products API – :8003

```bash
curl -X POST localhost:8003/products -H "Content-Type: application/json" -d '{"name":"Mouse","price":25.5,"description":"Inalambrico","stock":10}'
curl localhost:8003/products
curl localhost:8003/products/1
curl -X PUT localhost:8003/products/1 -H "Content-Type: application/json" -d '{"stock":7}'
curl -X DELETE localhost:8003/products/1
```

## Seguridad

- El repositorio **no contiene credenciales**. En AWS, las APIs se autentican con el **rol IAM de la tarea**: el SDK obtiene credenciales temporales del entorno de Fargate.
- `aws/.state/` (ARNs, IPs, políticas generadas) está en `.gitignore`.
- Las contraseñas de usuario se guardan en texto plano para simplificar la actividad. En producción se guardarían con hash (bcrypt/argon2).

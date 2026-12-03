package auth;

import java.net.URI;
import java.sql.*;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.*;
import software.amazon.awssdk.http.urlconnection.UrlConnectionHttpClient;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;
import software.amazon.awssdk.services.dynamodb.DynamoDbClientBuilder;
import software.amazon.awssdk.services.dynamodb.model.*;

/**
 * Capa de datos de Auth API (registro de intentos de login).
 * Una sola API, dos motores elegidos con DB_ENGINE:
 *   - sqlite   (por defecto, entorno local)
 *   - dynamodb (AWS, tabla indicada en DYNAMODB_TABLE)
 */
public interface LoginLogStore {
    void save(String email, boolean success) throws Exception;
    List<Map<String, Object>> list() throws Exception;

    static LoginLogStore create() throws Exception {
        Map<String, String> env = System.getenv();
        if (env.getOrDefault("DB_ENGINE", "sqlite").equalsIgnoreCase("dynamodb")) {
            System.out.println("[auth-api] motor de datos: DynamoDB (tabla " + env.get("DYNAMODB_TABLE") + ")");
            return new Dynamo(env.get("DYNAMODB_TABLE"), env.get("DYNAMODB_ENDPOINT"));
        }
        String path = env.getOrDefault("DB_PATH", "/data/auth.db");
        System.out.println("[auth-api] motor de datos: SQLite (" + path + ")");
        return new Sqlite(path);
    }

    static String now() {
        return LocalDateTime.now(ZoneOffset.UTC).format(DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss"));
    }

    // ---------------- SQLite ----------------
    final class Sqlite implements LoginLogStore {
        private final String url;

        Sqlite(String path) throws SQLException {
            this.url = "jdbc:sqlite:" + path;
            try (Connection c = DriverManager.getConnection(url); Statement s = c.createStatement()) {
                s.execute("CREATE TABLE IF NOT EXISTS login_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, email TEXT, success INTEGER, created_at TEXT DEFAULT CURRENT_TIMESTAMP)");
            }
        }

        public void save(String email, boolean success) throws SQLException {
            try (Connection c = DriverManager.getConnection(url);
                 PreparedStatement ps = c.prepareStatement("INSERT INTO login_logs (email, success, created_at) VALUES (?, ?, ?)")) {
                ps.setString(1, email);
                ps.setInt(2, success ? 1 : 0);
                ps.setString(3, now());
                ps.executeUpdate();
            }
        }

        public List<Map<String, Object>> list() throws SQLException {
            List<Map<String, Object>> out = new ArrayList<>();
            try (Connection c = DriverManager.getConnection(url); Statement s = c.createStatement();
                 ResultSet rs = s.executeQuery("SELECT id, email, success, created_at FROM login_logs ORDER BY id")) {
                while (rs.next()) {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("id", rs.getLong("id"));
                    row.put("email", rs.getString("email"));
                    row.put("success", rs.getInt("success") == 1);
                    row.put("created_at", rs.getString("created_at"));
                    out.add(row);
                }
            }
            return out;
        }
    }

    // ---------------- DynamoDB ----------------
    // Clave de particion numerica "id". El item id=0 es un contador atomico que genera los ids.
    final class Dynamo implements LoginLogStore {
        private final DynamoDbClient ddb;
        private final String table;

        Dynamo(String table, String endpoint) {
            this.table = table;
            DynamoDbClientBuilder b = DynamoDbClient.builder().httpClient(UrlConnectionHttpClient.create());
            if (endpoint != null && !endpoint.isBlank()) b.endpointOverride(URI.create(endpoint));
            this.ddb = b.build();
        }

        private long nextId() {
            UpdateItemResponse r = ddb.updateItem(UpdateItemRequest.builder()
                    .tableName(table)
                    .key(Map.of("id", AttributeValue.fromN("0")))
                    .updateExpression("ADD seq :one")
                    .expressionAttributeValues(Map.of(":one", AttributeValue.fromN("1")))
                    .returnValues(ReturnValue.UPDATED_NEW)
                    .build());
            return Long.parseLong(r.attributes().get("seq").n());
        }

        public void save(String email, boolean success) {
            ddb.putItem(PutItemRequest.builder().tableName(table).item(Map.of(
                    "id", AttributeValue.fromN(Long.toString(nextId())),
                    "email", AttributeValue.fromS(email),
                    "success", AttributeValue.fromBool(success),
                    "created_at", AttributeValue.fromS(now()))).build());
        }

        public List<Map<String, Object>> list() {
            List<Map<String, Object>> out = new ArrayList<>();
            ScanRequest req = ScanRequest.builder().tableName(table)
                    .filterExpression("id > :zero")
                    .expressionAttributeValues(Map.of(":zero", AttributeValue.fromN("0")))
                    .build();
            for (Map<String, AttributeValue> item : ddb.scanPaginator(req).items()) {
                Map<String, Object> row = new LinkedHashMap<>();
                row.put("id", Long.parseLong(item.get("id").n()));
                row.put("email", item.get("email").s());
                row.put("success", item.get("success").bool());
                row.put("created_at", item.get("created_at").s());
                out.add(row);
            }
            out.sort(Comparator.comparingLong(r -> (Long) r.get("id")));
            return out;
        }
    }
}

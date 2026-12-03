package auth;

import com.google.gson.Gson;
import com.google.gson.JsonObject;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;

public class Main {
    static final Gson GSON = new Gson();
    static final HttpClient HTTP = HttpClient.newHttpClient();
    static final String USERS_URL = System.getenv().getOrDefault("USERS_API_URL", "http://users-api:8000");
    static final String DB_ENGINE = System.getenv().getOrDefault("DB_ENGINE", "sqlite");
    static LoginLogStore store;

    record Login(String email, String password) {}

    public static void main(String[] args) throws Exception {
        store = LoginLogStore.create();
        HttpServer server = HttpServer.create(new InetSocketAddress(8001), 0);
        server.createContext("/health", ex -> send(ex, 200, Map.of("status", "ok", "service", "auth-api", "db_engine", DB_ENGINE)));
        server.createContext("/login", Main::login);
        server.createContext("/logins", Main::logins);
        server.start();
        System.out.println("Auth API en puerto 8001");
    }

    static void login(HttpExchange ex) throws IOException {
        if (!ex.getRequestMethod().equals("POST")) { send(ex, 405, Map.of("error", "metodo no permitido")); return; }
        Login body;
        try {
            body = GSON.fromJson(new String(ex.getRequestBody().readAllBytes(), StandardCharsets.UTF_8), Login.class);
        } catch (Exception e) {
            body = null;
        }
        if (body == null || body.email() == null || body.password() == null) {
            send(ex, 400, Map.of("error", "email y password son obligatorios")); return;
        }
        JsonObject res;
        try {
            // Comunicacion con Users API: valida las credenciales
            HttpRequest req = HttpRequest.newBuilder(URI.create(USERS_URL + "/users/validate"))
                    .header("Content-Type", "application/json")
                    .POST(HttpRequest.BodyPublishers.ofString(GSON.toJson(body))).build();
            res = GSON.fromJson(HTTP.send(req, HttpResponse.BodyHandlers.ofString()).body(), JsonObject.class);
        } catch (Exception e) {
            send(ex, 503, Map.of("error", "no se pudo contactar Users API: " + e.getMessage())); return;
        }
        boolean valid = res.get("valid").getAsBoolean();
        try {
            store.save(body.email(), valid);
        } catch (Exception e) {
            e.printStackTrace();
            send(ex, 500, Map.of("error", "no se pudo registrar el intento: " + e.getMessage())); return;
        }
        Map<String, Object> out = new HashMap<>();
        out.put("valid", valid);
        out.put("message", valid ? "credenciales validas" : "credenciales invalidas");
        if (valid) out.put("user", res.get("user"));
        send(ex, valid ? 200 : 401, out);
    }

    // Historial de intentos de login guardados en la base de Auth API
    static void logins(HttpExchange ex) throws IOException {
        if (!ex.getRequestMethod().equals("GET")) { send(ex, 405, Map.of("error", "metodo no permitido")); return; }
        try {
            send(ex, 200, store.list());
        } catch (Exception e) {
            e.printStackTrace();
            send(ex, 500, Map.of("error", e.getMessage()));
        }
    }

    static void send(HttpExchange ex, int code, Object body) throws IOException {
        byte[] out = GSON.toJson(body).getBytes(StandardCharsets.UTF_8);
        ex.getResponseHeaders().set("Content-Type", "application/json");
        ex.sendResponseHeaders(code, out.length);
        ex.getResponseBody().write(out);
        ex.close();
    }
}

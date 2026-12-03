package main

import (
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"strconv"
)

type Order struct {
	ID        int64   `json:"id" dynamodbav:"id"`
	UserID    int64   `json:"user_id" dynamodbav:"user_id"`
	ProductID int64   `json:"product_id" dynamodbav:"product_id"`
	Quantity  int     `json:"quantity" dynamodbav:"quantity"`
	Total     float64 `json:"total" dynamodbav:"total"`
	Status    string  `json:"status" dynamodbav:"status"`
	CreatedAt string  `json:"created_at" dynamodbav:"created_at"`
}

var (
	store       Store
	usersURL    = env("USERS_API_URL", "http://users-api:8000")
	productsURL = env("PRODUCTS_API_URL", "http://products-api:8003")
)

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func reply(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, msg string) {
	reply(w, code, map[string]string{"error": msg})
}

// fetch consulta otro microservicio; devuelve false si el recurso no existe
func fetch(url string, out any) (bool, error) {
	res, err := http.Get(url)
	if err != nil {
		return false, err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return false, nil
	}
	return true, json.NewDecoder(res.Body).Decode(out)
}

func pathID(r *http.Request) int64 {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	return id // 0 si no es un numero: se responde 404
}

func main() {
	store = newStore()

	http.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		reply(w, 200, map[string]string{"status": "ok", "service": "orders-api", "db_engine": env("DB_ENGINE", "sqlite")})
	})

	http.HandleFunc("POST /orders", func(w http.ResponseWriter, r *http.Request) {
		var o Order
		if json.NewDecoder(r.Body).Decode(&o) != nil || o.UserID == 0 || o.ProductID == 0 || o.Quantity <= 0 {
			fail(w, 400, "user_id, product_id y quantity son obligatorios")
			return
		}
		// Comunicacion con Users API
		var user map[string]any
		if ok, err := fetch(fmt.Sprintf("%s/users/%d", usersURL, o.UserID), &user); err != nil || !ok {
			fail(w, 400, "el usuario no existe en Users API")
			return
		}
		// Comunicacion con Products API
		var product struct {
			Price float64 `json:"price"`
		}
		if ok, err := fetch(fmt.Sprintf("%s/products/%d", productsURL, o.ProductID), &product); err != nil || !ok {
			fail(w, 400, "el producto no existe en Products API")
			return
		}
		o.Total = product.Price * float64(o.Quantity)
		created, err := store.Create(r.Context(), o)
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		reply(w, 201, created)
	})

	http.HandleFunc("GET /orders", func(w http.ResponseWriter, r *http.Request) {
		list, err := store.List(r.Context())
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		reply(w, 200, list)
	})

	http.HandleFunc("GET /orders/{id}", func(w http.ResponseWriter, r *http.Request) {
		o, ok, err := store.Get(r.Context(), pathID(r))
		if err != nil {
			fail(w, 500, err.Error())
		} else if !ok {
			fail(w, 404, "no encontrado")
		} else {
			reply(w, 200, o)
		}
	})

	http.HandleFunc("PUT /orders/{id}", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Status string `json:"status"`
		}
		if json.NewDecoder(r.Body).Decode(&body) != nil || body.Status == "" {
			fail(w, 400, "status es obligatorio")
			return
		}
		o, ok, err := store.UpdateStatus(r.Context(), pathID(r), body.Status)
		if err != nil {
			fail(w, 500, err.Error())
		} else if !ok {
			fail(w, 404, "no encontrado")
		} else {
			reply(w, 200, o)
		}
	})

	http.HandleFunc("DELETE /orders/{id}", func(w http.ResponseWriter, r *http.Request) {
		ok, err := store.Delete(r.Context(), pathID(r))
		if err != nil {
			fail(w, 500, err.Error())
		} else if !ok {
			fail(w, 404, "no encontrado")
		} else {
			reply(w, 200, map[string]string{"message": "pedido eliminado"})
		}
	})

	log.Println("Orders API en puerto 8002")
	log.Fatal(http.ListenAndServe(":8002", nil))
}

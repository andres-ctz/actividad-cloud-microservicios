package main

import (
	"context"
	"database/sql"
	"errors"
	"log"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/feature/dynamodb/attributevalue"
	"github.com/aws/aws-sdk-go-v2/service/dynamodb"
	"github.com/aws/aws-sdk-go-v2/service/dynamodb/types"
	_ "modernc.org/sqlite"
)

// Store es la capa de datos. La API es una sola; el motor se elige con DB_ENGINE:
//   - sqlite   (por defecto, entorno local)
//   - dynamodb (AWS, tabla indicada en DYNAMODB_TABLE)
type Store interface {
	Create(ctx context.Context, o Order) (Order, error)
	List(ctx context.Context) ([]Order, error)
	Get(ctx context.Context, id int64) (Order, bool, error)
	UpdateStatus(ctx context.Context, id int64, status string) (Order, bool, error)
	Delete(ctx context.Context, id int64) (bool, error)
}

func newStore() Store {
	if strings.ToLower(env("DB_ENGINE", "sqlite")) == "dynamodb" {
		table := os.Getenv("DYNAMODB_TABLE")
		log.Printf("[orders-api] motor de datos: DynamoDB (tabla %s)", table)
		s, err := newDynamoStore(context.Background(), table, os.Getenv("DYNAMODB_ENDPOINT"))
		if err != nil {
			log.Fatal(err)
		}
		return s
	}
	path := env("DB_PATH", "/data/orders.db")
	log.Printf("[orders-api] motor de datos: SQLite (%s)", path)
	s, err := newSQLiteStore(path)
	if err != nil {
		log.Fatal(err)
	}
	return s
}

func now() string { return time.Now().UTC().Format("2006-01-02 15:04:05") }

// ---------------- SQLite ----------------

type sqliteStore struct{ db *sql.DB }

const cols = "id, user_id, product_id, quantity, total, status, created_at"

func newSQLiteStore(path string) (*sqliteStore, error) {
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	_, err = db.Exec(`CREATE TABLE IF NOT EXISTS orders (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		user_id INTEGER NOT NULL,
		product_id INTEGER NOT NULL,
		quantity INTEGER NOT NULL,
		total REAL NOT NULL,
		status TEXT NOT NULL DEFAULT 'pendiente',
		created_at TEXT DEFAULT CURRENT_TIMESTAMP)`)
	return &sqliteStore{db}, err
}

func scanOrder(row interface{ Scan(...any) error }) (Order, error) {
	var o Order
	err := row.Scan(&o.ID, &o.UserID, &o.ProductID, &o.Quantity, &o.Total, &o.Status, &o.CreatedAt)
	return o, err
}

func (s *sqliteStore) Get(ctx context.Context, id int64) (Order, bool, error) {
	o, err := scanOrder(s.db.QueryRowContext(ctx, "SELECT "+cols+" FROM orders WHERE id=?", id))
	if errors.Is(err, sql.ErrNoRows) {
		return o, false, nil
	}
	return o, err == nil, err
}

func (s *sqliteStore) Create(ctx context.Context, o Order) (Order, error) {
	res, err := s.db.ExecContext(ctx, "INSERT INTO orders (user_id, product_id, quantity, total, status, created_at) VALUES (?, ?, ?, ?, ?, ?)",
		o.UserID, o.ProductID, o.Quantity, o.Total, "pendiente", now())
	if err != nil {
		return o, err
	}
	id, _ := res.LastInsertId()
	created, _, err := s.Get(ctx, id)
	return created, err
}

func (s *sqliteStore) List(ctx context.Context) ([]Order, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT "+cols+" FROM orders ORDER BY id")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	list := []Order{}
	for rows.Next() {
		if o, err := scanOrder(rows); err == nil {
			list = append(list, o)
		}
	}
	return list, rows.Err()
}

func (s *sqliteStore) UpdateStatus(ctx context.Context, id int64, status string) (Order, bool, error) {
	res, err := s.db.ExecContext(ctx, "UPDATE orders SET status=? WHERE id=?", status, id)
	if err != nil {
		return Order{}, false, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return Order{}, false, nil
	}
	return s.Get(ctx, id)
}

func (s *sqliteStore) Delete(ctx context.Context, id int64) (bool, error) {
	res, err := s.db.ExecContext(ctx, "DELETE FROM orders WHERE id=?", id)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n > 0, nil
}

// ---------------- DynamoDB ----------------
// Clave de partición numérica "id". El item id=0 es un contador atómico que genera los ids.

type dynamoStore struct {
	c     *dynamodb.Client
	table *string
}

func newDynamoStore(ctx context.Context, table, endpoint string) (*dynamoStore, error) {
	cfg, err := config.LoadDefaultConfig(ctx)
	if err != nil {
		return nil, err
	}
	c := dynamodb.NewFromConfig(cfg, func(o *dynamodb.Options) {
		if endpoint != "" {
			o.BaseEndpoint = aws.String(endpoint)
		}
	})
	return &dynamoStore{c, aws.String(table)}, nil
}

func idKey(id int64) map[string]types.AttributeValue {
	return map[string]types.AttributeValue{"id": &types.AttributeValueMemberN{Value: strconv.FormatInt(id, 10)}}
}

func isConditionFailed(err error) bool {
	var ccf *types.ConditionalCheckFailedException
	return errors.As(err, &ccf)
}

func (s *dynamoStore) nextID(ctx context.Context) (int64, error) {
	out, err := s.c.UpdateItem(ctx, &dynamodb.UpdateItemInput{
		TableName:                 s.table,
		Key:                       idKey(0),
		UpdateExpression:          aws.String("ADD seq :one"),
		ExpressionAttributeValues: map[string]types.AttributeValue{":one": &types.AttributeValueMemberN{Value: "1"}},
		ReturnValues:              types.ReturnValueUpdatedNew,
	})
	if err != nil {
		return 0, err
	}
	var seq int64
	err = attributevalue.Unmarshal(out.Attributes["seq"], &seq)
	return seq, err
}

func (s *dynamoStore) Create(ctx context.Context, o Order) (Order, error) {
	id, err := s.nextID(ctx)
	if err != nil {
		return o, err
	}
	o.ID, o.Status, o.CreatedAt = id, "pendiente", now()
	item, err := attributevalue.MarshalMap(o)
	if err != nil {
		return o, err
	}
	_, err = s.c.PutItem(ctx, &dynamodb.PutItemInput{TableName: s.table, Item: item})
	return o, err
}

func (s *dynamoStore) List(ctx context.Context) ([]Order, error) {
	p := dynamodb.NewScanPaginator(s.c, &dynamodb.ScanInput{
		TableName:                 s.table,
		FilterExpression:          aws.String("id > :zero"),
		ExpressionAttributeValues: map[string]types.AttributeValue{":zero": &types.AttributeValueMemberN{Value: "0"}},
	})
	list := []Order{}
	for p.HasMorePages() {
		page, err := p.NextPage(ctx)
		if err != nil {
			return nil, err
		}
		var batch []Order
		if err := attributevalue.UnmarshalListOfMaps(page.Items, &batch); err != nil {
			return nil, err
		}
		list = append(list, batch...)
	}
	// ordenar por id para que la salida sea igual a la de SQLite
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && list[j-1].ID > list[j].ID; j-- {
			list[j-1], list[j] = list[j], list[j-1]
		}
	}
	return list, nil
}

func (s *dynamoStore) Get(ctx context.Context, id int64) (Order, bool, error) {
	var o Order
	if id <= 0 {
		return o, false, nil
	}
	out, err := s.c.GetItem(ctx, &dynamodb.GetItemInput{TableName: s.table, Key: idKey(id)})
	if err != nil || out.Item == nil {
		return o, false, err
	}
	err = attributevalue.UnmarshalMap(out.Item, &o)
	return o, err == nil, err
}

func (s *dynamoStore) UpdateStatus(ctx context.Context, id int64, status string) (Order, bool, error) {
	var o Order
	if id <= 0 {
		return o, false, nil
	}
	out, err := s.c.UpdateItem(ctx, &dynamodb.UpdateItemInput{
		TableName:                 s.table,
		Key:                       idKey(id),
		UpdateExpression:          aws.String("SET #s = :s"),
		ConditionExpression:       aws.String("attribute_exists(id)"),
		ExpressionAttributeNames:  map[string]string{"#s": "status"},
		ExpressionAttributeValues: map[string]types.AttributeValue{":s": &types.AttributeValueMemberS{Value: status}},
		ReturnValues:              types.ReturnValueAllNew,
	})
	if isConditionFailed(err) {
		return o, false, nil
	}
	if err != nil {
		return o, false, err
	}
	err = attributevalue.UnmarshalMap(out.Attributes, &o)
	return o, err == nil, err
}

func (s *dynamoStore) Delete(ctx context.Context, id int64) (bool, error) {
	if id <= 0 {
		return false, nil
	}
	_, err := s.c.DeleteItem(ctx, &dynamodb.DeleteItemInput{
		TableName:           s.table,
		Key:                 idKey(id),
		ConditionExpression: aws.String("attribute_exists(id)"),
	})
	if isConditionFailed(err) {
		return false, nil
	}
	return err == nil, err
}

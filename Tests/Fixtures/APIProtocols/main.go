package main

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/graphql-go/graphql"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/health"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/reflection"
	"google.golang.org/grpc/status"
)

type graphQLRequest struct {
	Query         string         `json:"query"`
	OperationName string         `json:"operationName"`
	Variables     map[string]any `json:"variables"`
}

func graphQLHandler() http.Handler {
	order := graphql.NewObject(graphql.ObjectConfig{
		Name: "Order",
		Fields: graphql.Fields{
			"id":     {Type: graphql.ID},
			"status": {Type: graphql.String},
		},
	})
	query := graphql.NewObject(graphql.ObjectConfig{
		Name: "Query",
		Fields: graphql.Fields{
			"order": {
				Type: order,
				Args: graphql.FieldConfigArgument{"id": {Type: graphql.NewNonNull(graphql.ID)}},
				Resolve: func(params graphql.ResolveParams) (interface{}, error) {
					return map[string]any{"id": params.Args["id"], "status": "PAID"}, nil
				},
			},
			"broken": {
				Type: graphql.String,
				Resolve: func(graphql.ResolveParams) (interface{}, error) {
					return nil, errors.New("The order service is temporarily unavailable")
				},
			},
		},
	})
	mutation := graphql.NewObject(graphql.ObjectConfig{
		Name: "Mutation",
		Fields: graphql.Fields{
			"reserveOrder": {
				Type: order,
				Args: graphql.FieldConfigArgument{"id": {Type: graphql.NewNonNull(graphql.ID)}},
				Resolve: func(params graphql.ResolveParams) (interface{}, error) {
					return map[string]any{"id": params.Args["id"], "status": "RESERVED"}, nil
				},
			},
		},
	})
	schema, err := graphql.NewSchema(graphql.SchemaConfig{Query: query, Mutation: mutation})
	if err != nil {
		log.Fatal(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /graphql", func(w http.ResponseWriter, r *http.Request) {
		if !strings.Contains(r.Header.Get("Accept"), "application/graphql-response+json") ||
			r.Header.Get("Content-Type") != "application/json" {
			http.Error(w, "Expected GraphQL JSON headers", http.StatusBadRequest)
			return
		}
		var request graphQLRequest
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			http.Error(w, "Invalid request", http.StatusBadRequest)
			return
		}
		result := graphql.Do(graphql.Params{
			Schema:         schema,
			RequestString:  request.Query,
			OperationName:  request.OperationName,
			VariableValues: request.Variables,
			Context:        r.Context(),
		})
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(result)
	})
	return mux
}

func requireFixtureMetadata(ctx context.Context, request any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
	if info.FullMethod == "/grpc.health.v1.Health/Check" {
		values := metadata.ValueFromIncomingContext(ctx, "x-fixture")
		if len(values) != 1 || values[0] != "marika" {
			return nil, status.Error(codes.InvalidArgument, "The fixture expects x-fixture metadata")
		}
	}
	return handler(ctx, request)
}

func listener() net.Listener {
	result, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	return result
}

func main() {
	httpListener, grpcListener := listener(), listener()
	httpServer := &http.Server{Handler: graphQLHandler(), ReadHeaderTimeout: 5 * time.Second}
	grpcServer := grpc.NewServer(grpc.UnaryInterceptor(requireFixtureMetadata))
	healthServer := health.NewServer()
	healthServer.SetServingStatus("orders", healthpb.HealthCheckResponse_SERVING)
	healthpb.RegisterHealthServer(grpcServer, healthServer)
	reflection.Register(grpcServer)
	go func() { log.Fatal(httpServer.Serve(httpListener)) }()
	go func() { log.Fatal(grpcServer.Serve(grpcListener)) }()
	if err := json.NewEncoder(os.Stdout).Encode(map[string]string{
		"graphql": "http://" + httpListener.Addr().String(),
		"grpc":    "grpc://" + grpcListener.Addr().String(),
	}); err != nil {
		log.Fatal(err)
	}
	select {}
}

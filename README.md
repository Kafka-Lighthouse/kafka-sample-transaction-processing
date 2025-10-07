# kafka-sample-transaction-processing

A microservice-based financial application using Kafka for event streaming.

## Project Structure

- `services/` - Microservices
  - `api-gateway/` - Go service using Chi router
  - `transaction-processing/` - Java/Quarkus service
  - `authentication/` - Rust/Actix service
  - `user-management/` - Python/FastAPI service
  - `analytics-reporting/` - Python service for data analysis
  - `notification/` - Node.js notification service
- `tools/` - Utility applications
  - `load-generator/` - Go-based load testing tool
- `infrastructure/` - Infrastructure configuration
  - `kafka/` - Kafka setup and configuration
  - `docker/` - Docker-related files
  - `kubernetes/` - Kubernetes manifests
  - `terraform/` - Infrastructure as Code

## Development Setup

### Prerequisites

- Docker and Docker Compose
- Go 1.25+
- Java 25+
- Python 3.13+
- Node.js 22+
- Rust 1.90+

### Getting Started

1. Clone this repository
2. Run `docker-compose up -d` to start Kafka and related services
3. Follow the README in each service directory for further instructions
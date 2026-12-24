<p align="center">
  <img src="assets/database-hero.svg" width="100%" alt="Hotel Management Database — MySQL relational modelling, separate hardened V2 schema and historical coursework; a reservation model connects customers, rooms, bookings and the night ledger.">
</p>

# Hotel Management Database / Sistema de Gestão de Hotel

A **MySQL relational database project** demonstrating hotel operations: rooms, customers, staff, reservations and additional services. The repository includes an ER diagram, schema and sample data, queries, triggers, stored procedures and a cursor-based report. The focus is relational database design, business rules and SQL reporting.

**Technology:** MySQL 8.x · SQL (DDL, DML, joins and aggregation) · MySQL Workbench · relational modelling · stored routines.

**Two versions:** the [V2 schema](HARDENED-V2.md) builds on the original coursework with eight verified integrity and reporting improvements, including date-range and concurrent reservation handling. V2 installs alongside the original database as a separate lab.

**Start here:**
- [Hardened V2 — clean installation, business semantics and tests](HARDENED-V2.md)
- [Import and verify the database](Instructions.md#english--import-and-check)
- [Complete SQL dump](SQL-Ficheiros/SQL-Ficheiro.sql) — original MySQL dump, with schema, example records, triggers and routines
- [Portuguese project documentation](#documentação-original-em-português)

## Hardened V2 relationship model

```mermaid
erDiagram
    Clientes ||--o{ Reservas : books
    Quartos ||--o{ Reservas : houses
    Funcionarios ||--o{ Reservas : handles
    Reservas ||--o{ PedidosServico : includes
    Servicos ||--o{ PedidosServico : defines
    Funcionarios ||--o{ PedidosServico : handles
    Reservas ||--|{ ReservaNoites : occupies
    Quartos ||--o{ ReservaNoites : allocates
```

V2 adds an internal occupancy ledger, **ReservaNoites**. Its unique (room, night) key prevents overlapping writes, while **EstadoQuartoHoje** derives today’s displayed availability. See [V2 installation and semantics](HARDENED-V2.md) for the tested clean implementation.

## Historical database model

![Entity-relationship diagram for HotelManagement. Reservations reference customers, rooms and employees; service orders reference reservations, services and employees. Each table uses a primary ID and related records use foreign keys.](https://github.com/user-attachments/assets/18dbfb9b-77ac-4f42-ab0b-04a57d2bfa24)

| Table | Responsibility |
|---|---|
| `Quartos` | Rooms, type, nightly price, and current availability |
| `Clientes` | Customer details |
| `Funcionarios` | Staff position and salary |
| `Reservas` | Customer, room and employee references; check-in/out and reservation amount |
| `Servicos` | Available services and prices |
| `PedidosServico` | Reservation, service and employee references; quantity and price |

The SQL dump defines foreign keys between `Reservas` and `Clientes`, `Quartos`, and `Funcionarios`; `PedidosServico` references `Reservas`, `Servicos`, and `Funcionarios`. These relationships allow related records to be queried using joins.

## What the SQL demonstrates

- Four triggers demonstrate room-status changes, rejecting reservations for rooms not marked available, and duplicate room/service checks.
- Stored procedures cover creating a reservation, updating customer details and calculating reservation totals over a selected period.
- A fourth stored procedure uses a cursor to generate a room-reservation report.
- Example queries cover availability, bookings within a date range, customers with multiple bookings and available services.

The original coursework uses current room status to represent availability. V2 extends this to date-range booking integrity and concurrent reservations. The original example includes overlapping seed bookings; see [CI regression results](Instructions.md#reproduced-limitations-of-the-original-sql) for the comparison.

## Documentação original em português

Desenvolver um sistema de gestão de um hotel que permita o controlo de quartos, reservas, clientes e funcionários.

| Documento | Conteúdo |
|---|---|
| [Objetivos principais](Objetivos.md) | Requisitos do projeto |
| [Criação da BD e tabelas](Cria%C3%A7%C3%A3o%20Da%20Base%20de%20Dados.md) | DDL e descrição das entidades |
| [Inserção de dados](Inser%C3%A7%C3%A3o%20de%20Dados.md) | Exemplos de dados |
| [Consultas SQL](Consultas%20de%20SQL.md) | Consultas e agregações |
| [Triggers](Triggers.md) | Regras e testes de triggers |
| [Stored procedures](Stored%20Procedures.md) | Procedimentos e exemplos |
| [Cursores](Cursores.md) | Relatório e exemplos com cursores |
| [Criação e configuração](Cria%C3%A7%C3%A3o%20e%20Configura%C3%A7%C3%A3o.md) | Código SQL acompanhado de explicações |
| [Instruções](Instructions.md) | Importação, validação e sequência de estudo |

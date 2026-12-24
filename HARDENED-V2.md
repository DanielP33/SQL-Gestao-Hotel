# Hotel Management V2 — hardened educational schema

The [original SQL dump](SQL-Ficheiros/SQL-Ficheiro.sql) remains the historical coursework. This independent version uses a **new database, HotelManagementV2**, and fixes the reproduced integrity weaknesses with database constraints, a transactional occupancy ledger and explicit semantics. It is not an in-place migration of historical records or a production-ready booking system.

## Start a fresh disposable lab

Use MySQL 8.4, strict SQL mode, InnoDB, and an isolated local server you can discard. The import account needs permission to create the new database, tables, routines, triggers and views. Do not use a production or data-bearing server. From the repository directory (use your disposable server's port and authorised lab username):

```bash
mysql --host=127.0.0.1 --port=3307 --user=YOUR_LAB_USER --password < SQL-Ficheiros/hardened-v2.sql
mysql --host=127.0.0.1 --port=3307 --user=YOUR_LAB_USER --password < SQL-Ficheiros/hardened-v2-demo.sql
```

Enter the lab password at each prompt. The schema deliberately **fails if HotelManagementV2 already exists**, and does not drop anything. Do not use the MySQL client's **--force** option to skip errors. The optional demo inserts only synthetic records with explicit IDs into an empty V2 database; do not use it to initialise existing data.

Connect to the same disposable lab and try:

```sql
USE HotelManagementV2;

-- Reserve two future nights in room 101 using the synthetic fixture.
CALL RegistarReserva(
  1, 1, 1,
  DATE_ADD(CURRENT_DATE(), INTERVAL 10 DAY),
  DATE_ADD(CURRENT_DATE(), INTERVAL 12 DAY),
  200.00
);

-- Display current derived occupancy (a future booking is not occupied today).
SELECT Numero, Estado FROM EstadoQuartoHoje ORDER BY Numero;

-- Check which rooms appear available for the requested period.
CALL QuartosDisponiveisPeriodo(
  DATE_ADD(CURRENT_DATE(), INTERVAL 10 DAY),
  DATE_ADD(CURRENT_DATE(), INTERVAL 12 DAY)
);

-- Report full stored amounts of bookings that intersect this period.
CALL TotalReservasPeriodo(
  DATE_ADD(CURRENT_DATE(), INTERVAL 11 DAY),
  DATE_ADD(CURRENT_DATE(), INTERVAL 13 DAY)
);
```

The last report should return 200.00 on the fresh demo. Repeat the same booking and the overlapping nights are rejected. Only experiment with deletion, rescheduling and other writes in the disposable lab created for this purpose.

## Explicit V2 business semantics

| Problem addressed | V2 choice |
|---|---|
| Invalid reservation intervals and negative totals | Check-in must precede check-out; total is required and nonnegative. This lab intentionally bounds stays at 365 nights to keep the occupancy ledger bounded; adapt that limit only after review. |
| Nullable customer, room or employee booking references | All three are required, with foreign keys. Service-order references are also mandatory. |
| Duplicate room numbers or service names allowed on UPDATE | Database unique constraints cover INSERT and UPDATE. Service names use the schema's case/accent-insensitive collation. |
| Occupancy stays stuck after deleting a booking | Manual state is only **Operacional** or **Manutenção**. Occupancy is derived from booked nights on the database server's current date; it is not stored as a manual **Ocupado** flag. Deleting a reservation cascades only its internal occupancy nights, not service orders. |
| Overlap permitted when a room is manually set available | Each stay occupies the half-open date interval **[check-in, check-out)**: checkout day is free for an adjacent booking. The internal ledger has one unique key per room and night; inserts and reschedules maintain it transactionally. A duplicate night aborts the entire write and restores the original nights on a failed move. |
| Missing customer updates silently do nothing | The update procedure signals an error for an unknown customer ID; an unchanged existing record is a valid no-op. |
| Period total ignored bookings that started before the period | Any reservation that intersects the half-open report interval contributes its **full stored amount**, once. This is a booking-value report, not prorated room-night revenue or payment accounting. Invalid report periods are rejected. |

Other deliberate integrity choices: room/service prices and staff salary cannot be negative; service-order quantities must be positive and prices nonnegative. The database server's current date drives the display view and the restriction on entering maintenance with present/future bookings. A room in maintenance cannot receive a new booking or reschedule; an existing current/future booking must be resolved before setting maintenance. Past records remain historical. Reservations with associated service orders cannot be deleted until dependent orders are explicitly resolved; V2 does not silently discard them.

## Concurrent bookings and application access

The internal **ReservaNoites** ledger is maintained by triggers on **Reservas** (see the [V2 relationship diagram](README.md#hardened-v2-relationship-model)). The uniqueness key is authoritative even when two transactions attempt the same nights. The booking triggers lock the room row when checking operational status to coordinate with maintenance updates. An availability lookup remains a snapshot; only a successful write guarantees the requested booking at that moment. Multi-room reschedules may deadlock under contention, as with other transactional databases; handle deadlock/lock-timeout errors by rolling back and retrying an entire transaction where appropriate.

The schema owner creates the routines and triggers. For application use, choose a separate least-privilege account and grant only the needed public-table operations, read-only view access and individual public routine execution. **Do not grant direct INSERT/UPDATE/DELETE on ReservaNoites, execution of _RegistarNoites, or schema-changing privileges.** The internal routine also uses SQL SECURITY INVOKER, validates its interval and existing booking, and cannot elevate an ordinary caller's table privileges even if execution is accidentally granted. Privileged manual edits to the internal ledger or disabled constraints can bypass invariants; they are unsupported. For a strict missing-customer check under concurrency, the update procedure uses a locking current read before updating rather than trusting a stale transaction snapshot.

## Transitioning from the historical lab

V2 is a clean schema, not an automatic migration. Existing legacy bookings must not be copied blindly: the original example includes overlapping stays and a manually maintained occupancy state. First run the [read-only legacy preflight](SQL-Ficheiros/legacy-v2-preflight.sql) on a disposable copy of the old database:

```bash
mysql --host=127.0.0.1 --port=3307 --user=YOUR_LAB_USER --password < SQL-Ficheiros/legacy-v2-preflight.sql
```

Review every incompatibility count, resolve the data with appropriate business decisions, and explicitly map the old room status to the new operational state. Never copy **Ocupado** as an operational state: occupancy is derived from reservation dates. Because maintenance and overlapping historical data require review, this repository intentionally does not auto-correct, copy or delete legacy rows. V2 constraints will reject incompatible dates, totals, null relationships, duplicate keys and overlapping bookings when inserting into the clean schema.

For a real migration, take backups, validate row/relationship counts and accounting rules, rehearse a separately reviewed migration on a copy, and plan rollback. The original database and SQL dump remain untouched.

## Verification

The [CI workflow](.github/workflows/smoke.yml) installs the V2 SQL and demo in a fresh isolated MySQL 8.4 container. The [V2 regression script](tests/hardened-v2.sh) exercises normal and invalid writes, all constraints and public routines, atomic overlap rejection and update recovery, deletion and derived occupancy, reporting boundaries, rollback, competing concurrent booking/rescheduling/maintenance transactions, stale customer snapshots, and least-privilege app access. It also checks that re-importing the schema does not overwrite an existing V2 database.

The tests use only synthetic data. They do not certify every business policy, a real historical migration, network security, arbitrary client configurations, production performance, taxes or payments.

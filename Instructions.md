# Instructions / Instruções

> These instructions are for the unmodified historical database. For the separate hardened schema, see [Hotel Management V2](HARDENED-V2.md).

## English — import and check

### Prerequisites and scope

- A disposable **MySQL 8.x** server running locally and the `mysql` command-line client. The original dump header records MySQL client 8.0.36 and server 8.4.0, so MySQL 8.4 is the closest reproduction target; the project does not claim compatibility with other SQL engines or MariaDB.
- An authorised lab account able to create the database, tables, triggers and stored procedures and insert the seed rows. MySQL Workbench is optional for browsing the database and model.
- The [SQL dump](SQL-Ficheiros/SQL-Ficheiro.sql) is self-contained and creates/selects `HotelManagement`; it also includes `DROP TABLE IF EXISTS` and routine replacement statements. **Never import into a server that contains data you need to keep.** Use a fresh instance, not a production or shared database.
- The fixture uses placeholder `example.com` addresses and repeated-digit phone numbers. It should be treated as example data, not real customer records. Do not substitute real personal data.

### Import

Run from the root of your checked-out repository. Change the port and username below to match your disposable local server.

The original dump contains explicit `DEFINER` clauses tied to its source server. To avoid granting broad privileges or creating a network-accessible root account, use a temporary local copy that removes the original definer clauses. MySQL will then associate routines and triggers with the account running the import. The checked-in dump is unchanged.

Example for a POSIX shell with Python 3:

```bash
(
  set -e
  import_file=$(mktemp)
  trap 'rm -f -- "$import_file"' EXIT

  python3 - "$import_file" <<'PY'
from pathlib import Path
import sys

source = Path("SQL-Ficheiros/SQL-Ficheiro.sql").read_text(encoding="utf-8")
source = source.replace("/*!50017 DEFINER=`root`@`%`*/ ", "")
source = source.replace("DEFINER=`root`@`%` ", "")
Path(sys.argv[1]).write_text(source, encoding="utf-8")
PY

  # Use a non-default port if that is how your lab is configured.
  mysql --host=127.0.0.1 --port=3307 --user=YOUR_LAB_USER --password < "$import_file"
)
```

Enter your own lab password when prompted; do not put it in the command or repository. If import fails, stop and inspect the error rather than suppressing it or granting global privileges. The manual Portuguese materials below are a separate learning path, not additional steps required after importing the full dump.

### Read-only verification

Connect to the same disposable server using `mysql --host=127.0.0.1 --port=3307 --user=YOUR_LAB_USER --password` and run the following SQL:

```sql
USE HotelManagement;
SHOW TABLES;
SHOW TRIGGERS;
SHOW PROCEDURE STATUS WHERE Db = 'HotelManagement';

SELECT 'Clientes' AS Tabela, COUNT(*) AS Linhas FROM Clientes
UNION ALL SELECT 'Funcionarios', COUNT(*) FROM Funcionarios
UNION ALL SELECT 'Quartos', COUNT(*) FROM Quartos
UNION ALL SELECT 'Reservas', COUNT(*) FROM Reservas
UNION ALL SELECT 'Servicos', COUNT(*) FROM Servicos
UNION ALL SELECT 'PedidosServico', COUNT(*) FROM PedidosServico;

SELECT Numero, Tipo, Preco, Estado
FROM Quartos
WHERE Estado = 'Disponível';

CALL TotalReservasPeriodo('2024-07-01', '2024-08-31');
```

The dump defines six tables, four triggers and four stored procedures. The isolated CI import verified these expected seed row counts:

| Table | Rows |
|---|---:|
| Clientes | 5 |
| Funcionarios | 5 |
| Quartos | 6 |
| Reservas | 6 |
| Servicos | 6 |
| PedidosServico | 6 |

The [GitHub Actions smoke workflow](.github/workflows/smoke.yml) imports a temporary definer-normalised copy into a disposable MySQL 8.4 container. It checks the table, trigger and procedure counts, all six seed row counts, available room 106 and the read-only booking-period total of 3400.00. The [regression script](tests/mysql-regression.sh) also executes all four original triggers and stored procedures, checks normal and invalid inserts, foreign-key rejections, customer updates, cursor output, and transaction rollback. Its synthetic writes run only against a fresh CI container and are rolled back; original seed counts and available-room status are checked again at the end. It does not certify every possible application input, concurrent transaction pattern, lab account, or production configuration. The original trigger/procedure scripts below include operations that change database state; run them only on a fresh disposable copy and review the statements before execution.

After experimenting, remove only the disposable database/server you created, and retain no customer records or secrets. Do not delete anything on a shared server.

### Reproduced limitations of the original SQL

Actual MySQL 8.4 regression testing confirmed the following existing behaviors. The SQL dump is preserved as the original learning project, not silently rewritten to behave like a production booking engine.

| Finding | What to consider in a future implementation |
|---|---|
| A booking can have reversed dates and a negative total. | Validate date order and price, then add appropriate constraints. |
| A reservation accepts NULL customer, room and employee references. | Decide which relationships are mandatory before adding NOT NULL constraints. |
| Duplicate room numbers and duplicate service names are rejected on INSERT but can be introduced with UPDATE. | Consider unique constraints and case/collation rules rather than insert-only triggers. |
| Deleting a reservation leaves the room marked occupied. | Define room-state transitions and derive availability from booking data. |
| Resetting a room to available manually allows an overlapping booking. | Use date-range overlap prevention and transactional locking. |
| Updating a missing customer ID through the procedure returns without changing a row. | Decide whether missing records should signal a clear error. |
| The total procedure uses check-in dates, excluding stays that overlap the requested range but started earlier. | Clarify the intended accounting period semantics before changing it. |

Normal duplicate INSERT errors are MySQL 1644 (user-defined trigger/procedure signal); invalid foreign keys produce 1452, referenced DELETE produces 1451, and a NULL service name produces 1048. The regressions verify these expected errors. The eight limitation assertions are explicitly labelled as observations, not passing business requirements. A concurrent stress test and full scheduling/accounting policy validation remain out of scope.

## Português — sequência original

1. Consulte a [criação e configuração](Cria%C3%A7%C3%A3o%20e%20Configura%C3%A7%C3%A3o.md).
2. Faça as [consultas](Consultas%20de%20SQL.md).
3. Teste os [triggers](Triggers.md).
4. Teste os [stored procedures](Stored%20Procedures.md).
5. Teste os [cursores](Cursores.md).

**Nota:** use uma instância MySQL local descartável. O ficheiro SQL inclui instruções que substituem tabelas e procedimentos; não o execute numa base de dados que contenha dados importantes. Os testes dos triggers e procedimentos alteram dados.

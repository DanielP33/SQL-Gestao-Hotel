#!/usr/bin/env bash
# Actual MySQL 8.4 regression; never connect this test to an existing server.
set -euo pipefail

[[ "${GITHUB_ACTIONS:-}" == true && -n "${RUNNER_TEMP:-}" ]] || {
  echo 'Run this test only on an isolated GitHub Actions runner.'
  exit 2
}
umask 077
export MYSQL_ROOT_PASSWORD="$(openssl rand -hex 24)"
echo "::add-mask::$MYSQL_ROOT_PASSWORD"
container="hotel-v2-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}"
logs="$(mktemp -d "$RUNNER_TEMP/hotel-v2.XXXXXX")"
cleanup() {
  docker rm -fv "$container" >/dev/null 2>&1 || true
  rm -rf -- "$logs"
}
trap cleanup EXIT

mysql_exec() {
  docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$container" \
    mysql --protocol=tcp --host=127.0.0.1 --user=root --connect-timeout=3 \
    --default-character-set=utf8mb4 --batch --skip-column-names --unbuffered "$@"
}
query() {
  mysql_exec --database=HotelManagementV2 -e "$1"
}

check() {
  local label="$1" actual="$2" expected="$3"
  if [[ "$actual" != "$expected" ]]; then
    printf 'FAIL: %s: expected %q, got %q\n' "$label" "$expected" "$actual"
    exit 1
  fi
  printf 'PASS: %s\n' "$label"
}
expect_error() {
  local label="$1" code="$2" sql="$3" output
  if output="$(query "$sql" 2>&1)"; then
    printf 'FAIL: %s unexpectedly succeeded\n' "$label"; exit 1
  fi
  if [[ "$output" != *"ERROR $code ("* ]]; then
    printf 'FAIL: %s (expected %s)\n%s\n' "$label" "$code" "$output"; exit 1
  fi
  printf 'PASS: %s (expected ERROR %s)\n' "$label" "$code"
}

docker run -d --name "$container" --network none -e MYSQL_ROOT_PASSWORD mysql:8.4
ready=0
for ((seconds=0; seconds<120; seconds+=2)); do
  if [[ "$(mysql_exec -e 'SELECT 1' 2>/dev/null || true)" == 1 ]]; then
    ready=1
    break
  fi
  sleep 2
done
if [[ "$ready" != 1 ]]; then
  echo 'MySQL did not reach TCP readiness.'; docker ps -a --filter "name=$container"; exit 1
fi
version="$(mysql_exec -e 'SELECT VERSION()')"
[[ "$version" == 8.4.* ]]
echo "PASS: disposable MySQL $version ready"

# The same entrypoint documented for users: raw V2 schema, then demo fixtures.
mysql_exec < SQL-Ficheiros/hardened-v2.sql
mysql_exec < SQL-Ficheiros/hardened-v2-demo.sql
if repeat_error="$(mysql_exec < SQL-Ficheiros/hardened-v2.sql 2>&1)"; then
  echo 'FAIL: repeated schema import unexpectedly succeeded'; exit 1
fi
[[ "$repeat_error" == *'ERROR 1007 ('* ]]
echo 'PASS: repeated schema import refuses an existing V2 database (ERROR 1007)'
check 'six public tables and one internal ledger' "$(query "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='HotelManagementV2' AND TABLE_TYPE='BASE TABLE'")" 7
check 'all seven tables use InnoDB' "$(query "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='HotelManagementV2' AND ENGINE='InnoDB'")" 7
check 'derived occupancy view exists' "$(query "SELECT COUNT(*) FROM information_schema.VIEWS WHERE TABLE_SCHEMA='HotelManagementV2'")" 1
check 'eight foreign keys' "$(query "SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA='HotelManagementV2' AND REFERENCED_TABLE_NAME IS NOT NULL")" 8
check 'five safety triggers' "$(query "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA='HotelManagementV2'")" 5
check 'six procedures including internal ledger helper' "$(query "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='HotelManagementV2' AND ROUTINE_TYPE='PROCEDURE'")" 6
check 'synthetic fixture rooms' "$(query 'SELECT COUNT(*) FROM Quartos')" 6

# Integrity violations: all writes are rejected by actual MySQL constraints.
expect_error 'reversed dates rejected' 3819 "CALL RegistarReserva(1,1,1,'2040-01-03','2040-01-02',10.00)"
expect_error 'same-day booking rejected' 3819 "CALL RegistarReserva(1,1,1,'2040-01-02','2040-01-02',10.00)"
expect_error 'negative total rejected' 3819 "CALL RegistarReserva(1,1,1,'2040-01-02','2040-01-03',-1.00)"
expect_error 'over-365-night booking rejected' 3819 "CALL RegistarReserva(1,1,1,'2040-01-01','2041-01-01',100.00)"
expect_error 'NULL total rejected' 1048 "CALL RegistarReserva(1,1,1,'2040-01-02','2040-01-03',NULL)"
expect_error 'NULL customer rejected' 1048 "CALL RegistarReserva(NULL,1,1,'2040-01-02','2040-01-03',10.00)"
expect_error 'NULL room rejected' 1048 "CALL RegistarReserva(1,NULL,1,'2040-01-02','2040-01-03',10.00)"
expect_error 'NULL employee rejected' 1048 "CALL RegistarReserva(1,1,NULL,'2040-01-02','2040-01-03',10.00)"
expect_error 'unknown room FK rejected' 1452 "CALL RegistarReserva(1,9999,1,'2040-01-02','2040-01-03',10.00)"
expect_error 'unknown customer FK rejected' 1452 "CALL RegistarReserva(9999,1,1,'2040-01-02','2040-01-03',10.00)"
expect_error 'unknown employee FK rejected' 1452 "CALL RegistarReserva(1,1,9999,'2040-01-02','2040-01-03',10.00)"
expect_error 'duplicate room INSERT rejected' 1062 "INSERT INTO Quartos (Numero,Tipo,Preco) VALUES (101,'Demo',1)"
expect_error 'duplicate room UPDATE rejected' 1062 "UPDATE Quartos SET Numero=101 WHERE ID=2"
expect_error 'duplicate service INSERT rejected' 1062 "INSERT INTO Servicos (Nome,Preco) VALUES ('Demo Breakfast',1)"
expect_error 'duplicate service UPDATE rejected case-insensitively' 1062 "UPDATE Servicos SET Nome='demo breakfast' WHERE ID=2"
expect_error 'maintenance room booking rejected' 1644 "CALL RegistarReserva(1,3,1,'2040-01-02','2040-01-03',10.00)"
expect_error 'negative room price rejected' 3819 "INSERT INTO Quartos (Numero,Tipo,Preco) VALUES (9101,'Demo',-1)"
expect_error 'negative service price rejected' 3819 "INSERT INTO Servicos (Nome,Preco) VALUES ('Invalid negative',-1)"
expect_error 'negative staff salary rejected' 3819 "INSERT INTO Funcionarios (Nome,Posicao,Salario) VALUES ('Invalid salary','Demo',-1)"
expect_error 'internal helper rejects an unbounded interval before allocating' 1644 "CALL _RegistarNoites(9999,1,'1900-01-01','2200-01-01')"
check 'invalid writes left no reservations or nights' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM Reservas),':',(SELECT COUNT(*) FROM ReservaNoites))")" 0:0

# Successful writes, transactional rollback, and derived occupancy.
check 'transaction creates a valid booking and nights then rolls both back' "$(query "START TRANSACTION; CALL RegistarReserva(1,1,1,'2040-01-02','2040-01-04',200); SELECT CONCAT((SELECT COUNT(*) FROM Reservas),':',(SELECT COUNT(*) FROM ReservaNoites)); ROLLBACK; SELECT CONCAT((SELECT COUNT(*) FROM Reservas),':',(SELECT COUNT(*) FROM ReservaNoites));")" $'1:2\n0:0'
check 'exact 365-night boundary succeeds and rollback releases every night' "$(query "START TRANSACTION; CALL RegistarReserva(1,1,1,'2040-01-01','2040-12-31',100); SELECT COUNT(*) FROM ReservaNoites; ROLLBACK; SELECT COUNT(*) FROM ReservaNoites;")" $'365\n0'
check 'today occupancy derives from booking; deleting releases it; rollback safe' "$(query "START TRANSACTION; CALL RegistarReserva(1,6,1,CURRENT_DATE(),DATE_ADD(CURRENT_DATE(),INTERVAL 1 DAY),150); SELECT Estado FROM EstadoQuartoHoje WHERE ID=6; DELETE FROM Reservas WHERE QuartoID=6; SELECT Estado FROM EstadoQuartoHoje WHERE ID=6; ROLLBACK; SELECT Estado FROM EstadoQuartoHoje WHERE ID=6;")" $'Ocupado\nDisponível\nDisponível'
query "CALL RegistarReserva(1,1,1,'2040-01-02','2040-01-04',200)"
expect_error 'internal helper cannot allocate nights inconsistent with an existing booking' 1644 "SET @booking=(SELECT ID FROM Reservas WHERE QuartoID=1); CALL _RegistarNoites(@booking,2,'2040-01-02','2040-01-04')"
expect_error 'overlapping direct INSERT rejected even after a free first night' 1644 "INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES (1,1,1,'2040-01-01','2040-01-03',80)"
check 'failed overlap left neither extra reservation nor partial ledger' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM Reservas WHERE QuartoID=1),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1 AND Noite='2040-01-01'))")" 1:2:0
query "CALL RegistarReserva(2,1,1,'2040-01-04','2040-01-06',300)"
check 'adjacent half-open bookings succeed' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM Reservas WHERE QuartoID=1),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1))")" 2:4
expect_error 'overlapping booking UPDATE rejected' 1644 "UPDATE Reservas SET DataCheckIn='2040-01-03',DataCheckOut='2040-01-05' WHERE QuartoID=1 AND DataCheckIn='2040-01-04'"
check 'failed UPDATE restores prior interval and ledger' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM Reservas WHERE QuartoID=1 AND DataCheckIn='2040-01-04' AND DataCheckOut='2040-01-06'),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1 AND Noite IN ('2040-01-04','2040-01-05')))")" 1:2
expect_error 'invalid date UPDATE rejected' 3819 "UPDATE Reservas SET DataCheckOut='2040-01-01' WHERE QuartoID=1 AND DataCheckIn='2040-01-02'"
expect_error 'negative amount UPDATE rejected' 3819 "UPDATE Reservas SET TotalReserva=-2 WHERE QuartoID=1 AND DataCheckIn='2040-01-02'"
query "UPDATE Reservas SET QuartoID=2 WHERE QuartoID=1 AND DataCheckIn='2040-01-04'"
check 'valid room move moves exactly its nights' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=2))")" 2:2
expect_error 'rescheduling into maintenance room rejected' 1644 "UPDATE Reservas SET QuartoID=3 WHERE QuartoID=2 AND DataCheckIn='2040-01-04'"
check 'rejected reschedule leaves original room and nights' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM Reservas WHERE QuartoID=2),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=2))")" 1:2
expect_error 'maintenance transition refuses a future booking' 1644 "UPDATE Quartos SET EstadoOperacional='Manutenção' WHERE ID=2"
check 'future bookings do not mark a room occupied today' "$(query 'SELECT Estado FROM EstadoQuartoHoje WHERE ID=1')" 'Disponível'

# Reporting semantics: full amounts of overlapping bookings, not proration.
check 'overlap period totals both booking amounts' "$(query "CALL TotalReservasPeriodo('2040-01-03','2040-01-05')")" 500.00
check 'checkout boundary excludes prior booking' "$(query "CALL TotalReservasPeriodo('2040-01-04','2040-01-05')")" 300.00
check 'disjoint period totals zero' "$(query "CALL TotalReservasPeriodo('2040-01-06','2040-01-07')")" 0.00
expect_error 'invalid report range rejected' 1644 "CALL TotalReservasPeriodo('2040-01-05','2040-01-05')"
expect_error 'NULL report boundary rejected' 1644 "CALL TotalReservasPeriodo(NULL,'2040-01-05')"
expect_error 'invalid room-report range rejected' 1644 "CALL RelatorioReservasQuartos('2040-01-05','2040-01-04')"
expect_error 'invalid availability range rejected' 1644 "CALL QuartosDisponiveisPeriodo('2040-01-05','2040-01-04')"
report="$(query "CALL RelatorioReservasQuartos('2040-01-03','2040-01-05')")"
check 'room report counts overlapping bookings per room' "$(printf '%s\n' "$report" | awk -F '\t' '{print $1 ":" $6}')" $'1:1\n2:1'
availability="$(query "CALL QuartosDisponiveisPeriodo('2040-01-03','2040-01-05')")"
check 'period availability excludes booked and maintenance rooms' "$(printf '%s\n' "$availability" | awk -F '\t' '{print $1}')" $'4\n5\n6'

# Customer update and service-order integrity.
expect_error 'missing customer update signals error' 1644 "CALL AtualizarCliente(9999,'Missing','missing@example.com','000000000')"
query "CALL AtualizarCliente(1,'Demo Customer','customer@example.com','000000000')"
echo 'PASS: no-op update on existing customer succeeds'
check 'valid customer update preserves apostrophe and rollback restores value' "$(query "START TRANSACTION; CALL AtualizarCliente(1,'Demo O''Reilly','updated@example.com','123'); SELECT Nome FROM Clientes WHERE ID=1; ROLLBACK; SELECT Nome FROM Clientes WHERE ID=1;")" $'Demo O\'Reilly\nDemo Customer'
expect_error 'NULL service order reference rejected' 1048 "INSERT INTO PedidosServico (ReservaID,ServicoID,FuncionarioID,Quantidade,Preco) VALUES (NULL,1,1,1,10)"
expect_error 'zero service order quantity rejected' 3819 "SET @booking=(SELECT ID FROM Reservas WHERE QuartoID=1); INSERT INTO PedidosServico (ReservaID,ServicoID,FuncionarioID,Quantidade,Preco) VALUES (@booking,1,1,0,10)"
expect_error 'negative service order price rejected' 3819 "SET @booking=(SELECT ID FROM Reservas WHERE QuartoID=1); INSERT INTO PedidosServico (ReservaID,ServicoID,FuncionarioID,Quantidade,Preco) VALUES (@booking,1,1,1,-1)"
query "SET @booking=(SELECT ID FROM Reservas WHERE QuartoID=1); INSERT INTO PedidosServico (ReservaID,ServicoID,FuncionarioID,Quantidade,Preco) VALUES (@booking,1,1,1,10)"
expect_error 'booking deletion preserves referenced service orders' 1451 "DELETE FROM Reservas WHERE QuartoID=1"
check 'rejected deletion preserves occupancy ledger' "$(query 'SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1')" 2
query "DELETE FROM PedidosServico WHERE ReservaID=(SELECT ID FROM Reservas WHERE QuartoID=1); DELETE FROM Reservas WHERE QuartoID=1"
check 'booking deletion cascades internal nights' "$(query 'SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1')" 0
query "CALL RegistarReserva(1,1,1,'2040-01-02','2040-01-04',200)"
check 'released dates can be booked again' "$(query 'SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=1')" 2

# Two distinct real client processes; the first holds a transaction open.
# Require the second to be waiting while the first is still holding the row
# lock, then verify the post-commit/rollback result and ledger invariant.
run_race() {
  local name="$1" first_sql="$2" second_sql="$3" second_expected="$4"
  local first_log="$logs/$name-first.txt" second_log="$logs/$name-second.txt"
  local first_pid second_pid marker=0
  query "$first_sql" >"$first_log" 2>&1 & first_pid=$!
  for ((i=0;i<60;i++)); do
    if grep -qx 'LOCK_HELD' "$first_log"; then marker=1; break; fi
    if ! kill -0 "$first_pid" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if [[ "$marker" != 1 ]]; then
    wait "$first_pid" || true
    echo "FAIL: $name first transaction did not acquire its lock"; cat "$first_log"; exit 1
  fi

  query "$second_sql" >"$second_log" 2>&1 & second_pid=$!
  sleep 0.5
  if ! kill -0 "$first_pid" 2>/dev/null || ! kill -0 "$second_pid" 2>/dev/null; then
    wait "$first_pid" || true; wait "$second_pid" || true
    echo "FAIL: $name second transaction did not wait for held lock"; cat "$second_log"; exit 1
  fi
  if ! wait "$first_pid"; then
    echo "FAIL: $name first transaction failed"; cat "$first_log"; exit 1
  fi
  if wait "$second_pid"; then
    if [[ "$second_expected" != success ]]; then
      echo "FAIL: $name competing write unexpectedly succeeded"; exit 1
    fi
  else
    if [[ "$second_expected" == success ]] || ! grep -F "ERROR $second_expected (" "$second_log" >/dev/null; then
      echo "FAIL: $name competing write failed unexpectedly"; cat "$second_log"; exit 1
    fi
  fi
  printf 'PASS: %s (second waited, then %s)\n' "$name" "$second_expected"
}

run_race 'overlap with committed first booking' \
  "START TRANSACTION; CALL RegistarReserva(1,4,1,'2040-02-01','2040-02-03',100); SELECT 'LOCK_HELD'; SELECT SLEEP(5); COMMIT;" \
  "CALL RegistarReserva(2,4,1,'2040-02-02','2040-02-04',200)" 1644
check 'concurrent commit leaves one booking and two nights' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM Reservas WHERE QuartoID=4),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=4))")" 1:2

run_race 'overlap with concurrently rescheduled first booking' \
  "START TRANSACTION; UPDATE Reservas SET DataCheckIn='2040-02-05',DataCheckOut='2040-02-07' WHERE QuartoID=4; SELECT 'LOCK_HELD'; SELECT SLEEP(5); COMMIT;" \
  "CALL RegistarReserva(2,4,1,'2040-02-06','2040-02-08',200)" 1644
check 'concurrent reschedule releases old nights and reserves new nights only' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=4 AND Noite<'2040-02-05'),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=4 AND Noite>='2040-02-05'))")" 0:2

run_race 'overlap with rolled-back first booking' \
  "START TRANSACTION; CALL RegistarReserva(1,5,1,'2040-02-01','2040-02-03',100); SELECT 'LOCK_HELD'; SELECT SLEEP(5); ROLLBACK;" \
  "CALL RegistarReserva(2,5,1,'2040-02-02','2040-02-04',220)" success
check 'concurrent rollback lets only competing booking persist' "$(query "SELECT CONCAT((SELECT COUNT(*) FROM Reservas WHERE QuartoID=5),':',(SELECT SUM(TotalReserva) FROM Reservas WHERE QuartoID=5),':',(SELECT COUNT(*) FROM ReservaNoites WHERE QuartoID=5))")" 1:220.00:2

run_race 'maintenance waits behind a committed booking' \
  "START TRANSACTION; CALL RegistarReserva(1,6,1,'2040-03-01','2040-03-02',100); SELECT 'LOCK_HELD'; SELECT SLEEP(5); COMMIT;" \
  "UPDATE Quartos SET EstadoOperacional='Manutenção' WHERE ID=6" 1644
check 'room remains operational after competing maintenance fails' "$(query 'SELECT EstadoOperacional FROM Quartos WHERE ID=6')" 'Operacional'
query 'DELETE FROM Reservas WHERE QuartoID=6'
run_race 'booking waits behind committed maintenance' \
  "START TRANSACTION; UPDATE Quartos SET EstadoOperacional='Manutenção' WHERE ID=6; SELECT 'LOCK_HELD'; SELECT SLEEP(5); COMMIT;" \
  "CALL RegistarReserva(1,6,1,'2040-03-01','2040-03-02',100)" 1644
check 'maintenance room has no competing booking' "$(query "SELECT CONCAT((SELECT EstadoOperacional FROM Quartos WHERE ID=6),':',(SELECT COUNT(*) FROM Reservas WHERE QuartoID=6))")" 'Manutenção:0'

# Confirm missing customer existence checks are current reads, even when a
# transaction's repeatable-read snapshot pre-dates an insert or delete.
snapshot_race() {
  local name="$1" first_sql="$2" second_sql="$3" expected="$4"
  local output="$logs/$name.txt" pid marker=0
  query "$first_sql" >"$output" 2>&1 & pid=$!
  for ((i=0;i<60;i++)); do
    if grep -qx 'SNAPSHOT_READY' "$output"; then marker=1; break; fi
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if [[ "$marker" != 1 ]]; then
    wait "$pid" || true
    echo "FAIL: $name did not establish its snapshot"; exit 1
  fi
  query "$second_sql"
  if ! kill -0 "$pid" 2>/dev/null; then
    wait "$pid" || true
    echo "FAIL: $name did not retain the old snapshot while the other write committed"; exit 1
  fi
  if wait "$pid"; then
    [[ "$expected" == success ]] || { echo "FAIL: $name unexpectedly succeeded"; exit 1; }
  else
    [[ "$expected" != success ]] && grep -F "ERROR $expected (" "$output" >/dev/null || {
      echo "FAIL: $name unexpectedly failed"; cat "$output"; exit 1;
    }
  fi
  echo "PASS: $name ($expected)"
}
snapshot_race 'customer inserted after stale repeatable-read snapshot is found' \
  "SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ; START TRANSACTION; SELECT COUNT(*) FROM Clientes WHERE ID=7777; SELECT 'SNAPSHOT_READY'; SELECT SLEEP(5); CALL AtualizarCliente(7777,'CI updated','updated@example.com','123'); COMMIT;" \
  "INSERT INTO Clientes(ID,Nome,Email,Telefone) VALUES(7777,'CI inserted','new@example.com','123')" success
check 'current read updated newly committed customer' "$(query "SELECT Nome FROM Clientes WHERE ID=7777")" 'CI updated'
snapshot_race 'customer deleted after stale snapshot signals missing ID' \
  "SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ; START TRANSACTION; SELECT COUNT(*) FROM Clientes WHERE ID=7777; SELECT 'SNAPSHOT_READY'; SELECT SLEEP(5); CALL AtualizarCliente(7777,'CI should fail','missing@example.com','123'); COMMIT;" \
  "DELETE FROM Clientes WHERE ID=7777" 1644
check 'deleted synthetic customer remains absent' "$(query 'SELECT COUNT(*) FROM Clientes WHERE ID=7777')" 0

# Check an intentionally least-privilege app account in the disposable DB.
# Even an accidentally granted EXECUTE on the internal SECURITY INVOKER
# helper cannot write ledger entries without the underlying table privilege.
app_password="$(openssl rand -hex 24)"
echo "::add-mask::$app_password"
mysql_exec -e "CREATE USER 'hotel_v2_ci'@'127.0.0.1' IDENTIFIED BY '$app_password';
GRANT SELECT, INSERT, UPDATE, DELETE ON HotelManagementV2.Reservas TO 'hotel_v2_ci'@'127.0.0.1';
GRANT EXECUTE ON PROCEDURE HotelManagementV2.RegistarReserva TO 'hotel_v2_ci'@'127.0.0.1';
GRANT EXECUTE ON PROCEDURE HotelManagementV2._RegistarNoites TO 'hotel_v2_ci'@'127.0.0.1';"
app_query() {
  docker exec -i -e MYSQL_PWD="$app_password" "$container" \
    mysql --protocol=tcp --host=127.0.0.1 --user=hotel_v2_ci --connect-timeout=3 \
    --default-character-set=utf8mb4 --batch --skip-column-names \
    --database=HotelManagementV2 -e "$1"
}
check 'limited app user can use public booking procedure with ledger triggers' "$(app_query "START TRANSACTION; CALL RegistarReserva(1,1,1,'2040-05-01','2040-05-02',100); SELECT COUNT(*) FROM Reservas WHERE QuartoID=1 AND DataCheckIn='2040-05-01'; ROLLBACK;")" 1
check 'limited direct DML booking update and delete works via trigger privileges' "$(app_query "START TRANSACTION; INSERT INTO Reservas(ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES(1,1,1,'2040-05-01','2040-05-02',100); UPDATE Reservas SET DataCheckOut='2040-05-03' WHERE QuartoID=1 AND DataCheckIn='2040-05-01'; SELECT DATEDIFF(DataCheckOut,DataCheckIn) FROM Reservas WHERE QuartoID=1 AND DataCheckIn='2040-05-01'; DELETE FROM Reservas WHERE QuartoID=1 AND DataCheckIn='2040-05-01'; ROLLBACK;")" 2
if app_error="$(app_query "DELETE FROM ReservaNoites WHERE QuartoID=1" 2>&1)"; then
  echo 'FAIL: limited account wrote internal ledger'; exit 1
fi
[[ "$app_error" == *'ERROR 1142 ('* ]]
echo 'PASS: limited app account cannot delete internal ledger entries'
if app_error="$(app_query "SET @booking=(SELECT ID FROM Reservas WHERE QuartoID=1 AND DataCheckIn='2040-01-02'); CALL _RegistarNoites(@booking,1,'2040-01-02','2040-01-04')" 2>&1)"; then
  echo 'FAIL: invoker helper allowed direct ledger write'; exit 1
fi
[[ "$app_error" == *'ERROR 1142 ('* ]]
echo 'PASS: invoker helper cannot write ledger under deliberately insufficient app privileges'
mysql_exec -e "DROP USER 'hotel_v2_ci'@'127.0.0.1'"

# Check the authoritative ledger agrees with every remaining booking.
check 'each booking has exactly one entry per requested night' "$(query "SELECT COUNT(*) FROM Reservas R WHERE DATEDIFF(R.DataCheckOut,R.DataCheckIn) <> (SELECT COUNT(*) FROM ReservaNoites N WHERE N.ReservaID=R.ID)")" 0
check 'no ledger entry falls outside its own room or interval' "$(query "SELECT COUNT(*) FROM ReservaNoites N JOIN Reservas R ON R.ID=N.ReservaID WHERE N.QuartoID<>R.QuartoID OR N.Noite<R.DataCheckIn OR N.Noite>=R.DataCheckOut")" 0
check 'no duplicate occupancy pairs' "$(query "SELECT COUNT(*) FROM (SELECT QuartoID,Noite FROM ReservaNoites GROUP BY QuartoID,Noite HAVING COUNT(*)>1) conflicts")" 0
echo 'PASS: V2 constraints, reporting, rollback, atomic overlap, deletion, derived occupancy and concurrent booking/maintenance and stale-read scenarios.'

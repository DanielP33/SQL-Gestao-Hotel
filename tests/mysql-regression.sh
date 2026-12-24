#!/usr/bin/env bash
# Run only against the fresh disposable database container created by CI.
# Every successful write case is wrapped in a transaction and rolled back.
set -euo pipefail

container="${1:?pass the disposable CI container name}"
: "${MYSQL_ROOT_PASSWORD:?missing disposable lab password}"
if [[ "$container" != hotel-smoke-* ]]; then
  echo 'Refusing to test a database outside the disposable hotel CI container.'
  exit 2
fi

query() {
  docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$container" \
    mysql --protocol=tcp --host=127.0.0.1 --user=root --connect-timeout=3 \
    --default-character-set=utf8mb4 --batch --skip-column-names \
    --database=HotelManagement -e "$1"
}

check() {
  local label="$1" actual="$2" expected="$3"
  if [[ "$actual" != "$expected" ]]; then
    printf 'FAIL: %s: expected %q, got %q\n' "$label" "$expected" "$actual"
    exit 1
  fi
  printf 'PASS: %s\n' "$label"
}

known_gap() {
  local label="$1" actual="$2" expected="$3"
  if [[ "$actual" != "$expected" ]]; then
    printf 'CHANGED BEHAVIOR: %s: expected historical observation %q, got %q\n' "$label" "$expected" "$actual"
    exit 1
  fi
  printf 'KNOWN LIMITATION (reproduced, not fixed): %s\n' "$label"
}

expect_error() {
  local label="$1" code="$2" sql="$3" output
  if output="$(query "$sql" 2>&1)"; then
    printf 'FAIL: %s was unexpectedly accepted\n' "$label"
    exit 1
  fi
  if [[ "$output" != *"ERROR $code ("* ]]; then
    printf 'FAIL: %s returned an unexpected SQL error (expected %s)\n' "$label" "$code"
    printf '%s\n' "$output"
    exit 1
  fi
  printf 'PASS: %s (expected MySQL ERROR %s)\n' "$label" "$code"
}

# Schema and seed integrity.
check 'all six tables use InnoDB' "$(query "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='HotelManagement' AND ENGINE='InnoDB'")" 6
check 'six foreign-key relationships' "$(query "SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA='HotelManagement' AND REFERENCED_TABLE_NAME IS NOT NULL")" 6
check 'six reservation amounts sum to seed total' "$(query "CALL TotalReservasPeriodo('2024-07-01','2024-08-31')")" 3400.00
check 'empty date range totals zero' "$(query "CALL TotalReservasPeriodo('2040-01-01','2040-01-31')")" 0.00

# All four existing triggers and relevant storage constraints.
expect_error 'duplicate room INSERT rejected by trigger' 1644 "INSERT INTO Quartos (Numero,Tipo,Preco,Estado) VALUES (101,'CI',1.00,'Disponível')"
expect_error 'duplicate service INSERT rejected by trigger' 1644 "SET @existing=(SELECT Nome FROM Servicos WHERE ID=1); INSERT INTO Servicos (Nome,Preco) VALUES (@existing,1.00)"
expect_error 'occupied room INSERT rejected by trigger' 1644 "INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES (1,1,1,'2040-01-01','2040-01-02',10.00)"
expect_error 'missing reservation customer rejected by foreign key' 1452 "INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES (2147483000,6,1,'2040-01-01','2040-01-02',10.00)"
expect_error 'missing reservation room rejected by foreign key' 1452 "INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES (1,2147483000,1,'2040-01-01','2040-01-02',10.00)"
expect_error 'missing service reference rejected by foreign key' 1452 "INSERT INTO PedidosServico (ReservaID,ServicoID,FuncionarioID,Quantidade,Preco) VALUES (1,2147483000,1,1,10.00)"
expect_error 'referenced customer DELETE rejected by foreign key' 1451 "DELETE FROM Clientes WHERE ID=1"
expect_error 'NULL service name rejected by NOT NULL' 1048 "INSERT INTO Servicos (Nome,Preco) VALUES (NULL,10.00)"
check 'valid room INSERT and unique service INSERT succeed then rollback' "$(query "START TRANSACTION; INSERT INTO Quartos (Numero,Tipo,Preco,Estado) VALUES (9101,'CI',123.45,'Disponível'); INSERT INTO Servicos (Nome,Preco) VALUES ('CI test service',12.34); SELECT CONCAT((SELECT COUNT(*) FROM Quartos WHERE Numero=9101),':',(SELECT COUNT(*) FROM Servicos WHERE Nome='CI test service')); ROLLBACK;")" 1:1
check 'reservation AFTER INSERT trigger changes room status and rollback restores it' "$(query "START TRANSACTION; INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES (1,6,1,'2040-01-01','2040-01-02',10.00); SELECT Estado FROM Quartos WHERE ID=6; ROLLBACK; SELECT Estado FROM Quartos WHERE ID=6;")" $'Ocupado\nDisponível'
check 'valid service order INSERT then rollback' "$(query "START TRANSACTION; INSERT INTO PedidosServico (ReservaID,ServicoID,FuncionarioID,Quantidade,Preco) VALUES (1,1,1,123,12.34); SELECT COUNT(*) FROM PedidosServico WHERE Quantidade=123 AND Preco=12.34; ROLLBACK; SELECT COUNT(*) FROM PedidosServico WHERE Quantidade=123 AND Preco=12.34;")" $'1\n0'

# All four stored procedures: ordinary success, rejection, empty results.
expect_error 'RegistarReserva rejects an occupied room' 1644 "CALL RegistarReserva(1,1,1,'2040-01-01','2040-01-03',200.00)"
expect_error 'RegistarReserva rejects invalid customer FK' 1452 "CALL RegistarReserva(2147483000,6,1,'2040-01-01','2040-01-03',200.00)"
check 'RegistarReserva inserts available booking, updates room and total' "$(query "START TRANSACTION; CALL RegistarReserva(1,6,1,'2040-01-01','2040-01-03',200.00); SELECT Estado FROM Quartos WHERE ID=6; CALL TotalReservasPeriodo('2040-01-01','2040-01-31'); ROLLBACK; CALL TotalReservasPeriodo('2040-01-01','2040-01-31');")" $'Ocupado\n200.00\n0.00'
check 'AtualizarCliente handles apostrophe in synthetic customer name and rollback' "$(query "START TRANSACTION; INSERT INTO Clientes (Nome,Email,Telefone) VALUES ('CI fixture','ci@example.com','000000000'); SET @client=LAST_INSERT_ID(); CALL AtualizarCliente(@client,'CI O''Reilly','ci.updated@example.com','111111111'); SELECT CONCAT(Nome,':',Email,':',Telefone) FROM Clientes WHERE ID=@client; ROLLBACK; SELECT COUNT(*) FROM Clientes WHERE Email='ci.updated@example.com';")" $'CI O\'Reilly:ci.updated@example.com:111111111\n0'

report="$(query "CALL RelatorioReservasQuartos('2024-07-01','2024-08-31')")"
check 'cursor report counts the seeded bookings by room' "$(printf '%s\n' "$report" | awk -F '\t' '{print $1 ":" $6}' | sort -n)" $'1:2\n2:1\n3:1\n4:1\n5:1'
check 'cursor report returns no rows for an empty range' "$(query "CALL RelatorioReservasQuartos('2040-01-01','2040-01-31')")" ''

# Reproduce known weaknesses without changing the historical SQL or keeping writes.
# These observations are intentionally labelled limitations, not correct business rules.
known_gap 'reversed dates and negative reservation total are accepted' "$(query "START TRANSACTION; CALL RegistarReserva(1,6,1,'2040-01-05','2040-01-01',-5.00); SELECT CONCAT(DataCheckIn,':',DataCheckOut,':',TotalReserva) FROM Reservas WHERE QuartoID=6; ROLLBACK;")" '2040-01-05:2040-01-01:-5.00'
known_gap 'reservation with NULL customer, room and employee is accepted' "$(query "START TRANSACTION; INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES (NULL,NULL,NULL,'2040-02-01','2040-02-02',1.00); SELECT COUNT(*) FROM Reservas WHERE ClienteID IS NULL AND QuartoID IS NULL AND FuncionarioID IS NULL; ROLLBACK;")" 1
known_gap 'room-number duplicate can be created through UPDATE' "$(query "START TRANSACTION; UPDATE Quartos SET Numero=101 WHERE ID=6; SELECT COUNT(*) FROM Quartos WHERE Numero=101; ROLLBACK;")" 2
known_gap 'service-name duplicate can be created through UPDATE' "$(query "START TRANSACTION; SET @existing=(SELECT Nome FROM Servicos WHERE ID=1); UPDATE Servicos SET Nome=@existing WHERE ID=2; SELECT COUNT(*) FROM Servicos WHERE Nome=@existing; ROLLBACK;")" 2
known_gap 'deleting booking does not automatically make room available again' "$(query "START TRANSACTION; CALL RegistarReserva(1,6,1,'2040-01-01','2040-01-03',200.00); DELETE FROM Reservas WHERE QuartoID=6; SELECT Estado FROM Quartos WHERE ID=6; ROLLBACK;")" 'Ocupado'
known_gap 'manual availability reset permits an overlapping booking' "$(query "START TRANSACTION; UPDATE Quartos SET Estado='Disponível' WHERE ID=1; INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva) VALUES(1,1,1,'2024-07-15','2024-07-18',1.00); SELECT COUNT(*) FROM Reservas WHERE QuartoID=1 AND DataCheckIn='2024-07-15' AND DataCheckOut='2024-07-18'; ROLLBACK;")" 3
known_gap 'missing customer ID in update procedure silently changes no rows' "$(query "START TRANSACTION; CALL AtualizarCliente(2147483000,'CI missing','ci.missing@example.com','000000000'); SELECT COUNT(*) FROM Clientes WHERE ID=2147483000; ROLLBACK;")" 0
known_gap 'total procedure counts check-in dates, not overlapping stays' "$(query "CALL TotalReservasPeriodo('2024-07-16','2024-07-16')")" 0.00

# Confirm all original fixture rows and room availability remain after testing.
for pair in Clientes:5 Funcionarios:5 Quartos:6 Reservas:6 Servicos:6 PedidosServico:6; do
  table="${pair%:*}"; expected="${pair#*:}"
  check "$table seed count remains unchanged" "$(query "SELECT COUNT(*) FROM $table")" "$expected"
done
check 'available room remains 106' "$(query "SELECT Numero FROM Quartos WHERE Estado='Disponível'")" 106
check 'original booking-period total remains 3400.00' "$(query "CALL TotalReservasPeriodo('2024-07-01','2024-08-31')")" 3400.00
echo 'PASS: schema, valid/invalid writes, all triggers/procedures, rollback and historical limitation regressions.'

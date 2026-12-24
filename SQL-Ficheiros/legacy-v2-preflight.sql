-- Read-only preflight for a DISPOSABLE COPY of the original HotelManagement DB.
-- This does not migrate or correct data. Any nonzero incompatibility count
-- must be resolved and reviewed before manually importing into the empty V2.
USE HotelManagement;

SELECT 'invalid reservation date order' AS Finding, COUNT(*) AS IncompatibleRows
FROM Reservas WHERE DataCheckIn >= DataCheckOut
UNION ALL
SELECT 'booking duration exceeds V2 lab limit', COUNT(*)
FROM Reservas WHERE DATEDIFF(DataCheckOut, DataCheckIn)>365
UNION ALL
SELECT 'negative or missing reservation total', COUNT(*)
FROM Reservas WHERE TotalReserva<0 OR TotalReserva IS NULL
UNION ALL
SELECT 'missing reservation customer/room/staff', COUNT(*)
FROM Reservas WHERE ClienteID IS NULL OR QuartoID IS NULL OR FuncionarioID IS NULL
UNION ALL
SELECT 'duplicate room-number groups', COUNT(*)
FROM (SELECT Numero FROM Quartos GROUP BY Numero HAVING COUNT(*)>1) q
UNION ALL
SELECT 'duplicate service-name groups', COUNT(*)
FROM (SELECT Nome FROM Servicos GROUP BY Nome HAVING COUNT(*)>1) s
UNION ALL
SELECT 'overlapping reservation pairs', COUNT(*)
FROM Reservas a JOIN Reservas b
ON a.ID < b.ID AND a.QuartoID=b.QuartoID
AND a.DataCheckIn < b.DataCheckOut AND b.DataCheckIn < a.DataCheckOut
UNION ALL
SELECT 'missing service order references', COUNT(*)
FROM PedidosServico WHERE ReservaID IS NULL OR ServicoID IS NULL OR FuncionarioID IS NULL
UNION ALL
SELECT 'nonpositive service quantities or negative order prices', COUNT(*)
FROM PedidosServico WHERE Quantidade<=0 OR Preco<0
UNION ALL
SELECT 'negative room price', COUNT(*)
FROM Quartos WHERE Preco<0
UNION ALL
SELECT 'negative service price', COUNT(*)
FROM Servicos WHERE Preco<0
UNION ALL
SELECT 'negative staff salary', COUNT(*)
FROM Funcionarios WHERE Salario<0;

-- All room states need an explicit V2 conversion. Legacy 'Ocupado' is not
-- a V2 operational state and must never be copied into EstadoOperacional.
SELECT Estado AS LegacyRoomState, COUNT(*) AS Rooms
FROM Quartos GROUP BY Estado ORDER BY Estado;

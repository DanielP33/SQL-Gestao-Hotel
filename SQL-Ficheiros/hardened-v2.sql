-- Hardened educational V2. Original SQL-Ficheiro.sql is unchanged.
-- Deliberately fail if the distinct database already exists. Never use mysql --force.
CREATE DATABASE HotelManagementV2
  CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE HotelManagementV2;

CREATE TABLE Clientes (
  ID INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  Nome VARCHAR(100) NOT NULL,
  Email VARCHAR(100) NOT NULL,
  Telefone VARCHAR(15) NOT NULL
) ENGINE=InnoDB;

CREATE TABLE Funcionarios (
  ID INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  Nome VARCHAR(100) NOT NULL,
  Posicao VARCHAR(50) NOT NULL,
  Salario DECIMAL(10,2) NOT NULL,
  CONSTRAINT chk_funcionarios_salario CHECK (Salario >= 0)
) ENGINE=InnoDB;

-- Operational state is manual; occupancy is derived from booked nights.
CREATE TABLE Quartos (
  ID INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  Numero INT NOT NULL,
  Tipo VARCHAR(50) NOT NULL,
  Preco DECIMAL(10,2) NOT NULL,
  EstadoOperacional ENUM('Operacional','Manutenção') NOT NULL DEFAULT 'Operacional',
  CONSTRAINT uq_quartos_numero UNIQUE (Numero),
  CONSTRAINT chk_quartos_preco CHECK (Preco >= 0)
) ENGINE=InnoDB;

CREATE TABLE Servicos (
  ID INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  Nome VARCHAR(100) NOT NULL,
  Preco DECIMAL(10,2) NOT NULL,
  CONSTRAINT uq_servicos_nome UNIQUE (Nome),
  CONSTRAINT chk_servicos_preco CHECK (Preco >= 0)
) ENGINE=InnoDB;

CREATE TABLE Reservas (
  ID INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  ClienteID INT NOT NULL,
  QuartoID INT NOT NULL,
  FuncionarioID INT NOT NULL,
  DataCheckIn DATE NOT NULL,
  DataCheckOut DATE NOT NULL,
  TotalReserva DECIMAL(10,2) NOT NULL,
  CONSTRAINT fk_reservas_cliente FOREIGN KEY (ClienteID) REFERENCES Clientes(ID),
  CONSTRAINT fk_reservas_quarto FOREIGN KEY (QuartoID) REFERENCES Quartos(ID),
  CONSTRAINT fk_reservas_funcionario FOREIGN KEY (FuncionarioID) REFERENCES Funcionarios(ID),
  CONSTRAINT chk_reservas_datas CHECK (DataCheckIn < DataCheckOut),
  -- Explicit lab bound: one occupancy entry per night.
  CONSTRAINT chk_reservas_duracao CHECK (DATEDIFF(DataCheckOut, DataCheckIn) <= 365),
  CONSTRAINT chk_reservas_total CHECK (TotalReserva >= 0),
  KEY ix_reservas_periodo (QuartoID, DataCheckIn, DataCheckOut)
) ENGINE=InnoDB;

CREATE TABLE PedidosServico (
  ID INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  ReservaID INT NOT NULL,
  ServicoID INT NOT NULL,
  FuncionarioID INT NOT NULL,
  Quantidade INT NOT NULL,
  Preco DECIMAL(10,2) NOT NULL,
  CONSTRAINT fk_pedidos_reserva FOREIGN KEY (ReservaID) REFERENCES Reservas(ID),
  CONSTRAINT fk_pedidos_servico FOREIGN KEY (ServicoID) REFERENCES Servicos(ID),
  CONSTRAINT fk_pedidos_funcionario FOREIGN KEY (FuncionarioID) REFERENCES Funcionarios(ID),
  CONSTRAINT chk_pedidos_quantidade CHECK (Quantidade > 0),
  CONSTRAINT chk_pedidos_preco CHECK (Preco >= 0)
) ENGINE=InnoDB;

-- Internal occupancy ledger: the unique (room, night) key is the overlap
-- invariant, including concurrent transactions. Application users must not
-- have INSERT/UPDATE/DELETE privileges on this internal table.
CREATE TABLE ReservaNoites (
  QuartoID INT NOT NULL,
  Noite DATE NOT NULL,
  ReservaID INT NOT NULL,
  PRIMARY KEY (QuartoID, Noite),
  KEY ix_noites_reserva (ReservaID),
  CONSTRAINT fk_noites_quarto FOREIGN KEY (QuartoID) REFERENCES Quartos(ID),
  CONSTRAINT fk_noites_reserva FOREIGN KEY (ReservaID) REFERENCES Reservas(ID) ON DELETE CASCADE
) ENGINE=InnoDB;

DELIMITER $$

-- Internal helper, invoked only by INSERT/UPDATE triggers. No commits and no
-- result sets; a conflicting night aborts the caller's statement atomically.
CREATE PROCEDURE _RegistarNoites(
  IN p_ReservaID INT, IN p_QuartoID INT, IN p_Inicio DATE, IN p_Fim DATE
)
MODIFIES SQL DATA
SQL SECURITY INVOKER
BEGIN
  DECLARE v_noite DATE;
  DECLARE EXIT HANDLER FOR 1062
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room already booked for at least one requested night.';

  -- Defend the helper itself as well as the public booking table.
  IF p_Inicio IS NULL OR p_Fim IS NULL OR p_Inicio >= p_Fim
     OR DATEDIFF(p_Fim,p_Inicio) > 365 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid or over-limit ledger interval.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM Reservas
    WHERE ID=p_ReservaID AND QuartoID=p_QuartoID
      AND DataCheckIn=p_Inicio AND DataCheckOut=p_Fim
  ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Ledger allocation must match an existing booking.';
  END IF;

  SET v_noite = p_Inicio;
  WHILE v_noite < p_Fim DO
    INSERT INTO ReservaNoites (QuartoID, Noite, ReservaID)
    VALUES (p_QuartoID, v_noite, p_ReservaID);
    SET v_noite = DATE_ADD(v_noite, INTERVAL 1 DAY);
  END WHILE;
END$$

-- Lock the room row when checking operational status. This serializes
-- booking/rescheduling versus maintenance changes on the same room.
CREATE TRIGGER ReservasAntesInserir
BEFORE INSERT ON Reservas FOR EACH ROW
BEGIN
  DECLARE v_estado VARCHAR(20) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_estado = NULL;
  SELECT EstadoOperacional INTO v_estado
  FROM Quartos WHERE ID = NEW.QuartoID FOR UPDATE;

  IF v_estado = 'Manutenção' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room is under maintenance.';
  END IF;
  -- Missing room or NULL reference is rejected by the table constraints.
END$$

CREATE TRIGGER ReservasDepoisInserir
AFTER INSERT ON Reservas FOR EACH ROW
BEGIN
  CALL _RegistarNoites(NEW.ID, NEW.QuartoID, NEW.DataCheckIn, NEW.DataCheckOut);
END$$

CREATE TRIGGER ReservasAntesAtualizar
BEFORE UPDATE ON Reservas FOR EACH ROW
BEGIN
  DECLARE v_estado VARCHAR(20) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_estado = NULL;
  IF NEW.QuartoID <> OLD.QuartoID
     OR NEW.DataCheckIn <> OLD.DataCheckIn OR NEW.DataCheckOut <> OLD.DataCheckOut THEN
    SELECT EstadoOperacional INTO v_estado
    FROM Quartos WHERE ID = NEW.QuartoID FOR UPDATE;
    IF v_estado = 'Manutenção' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room is under maintenance.';
    END IF;
  END IF;
END$$

CREATE TRIGGER ReservasDepoisAtualizar
AFTER UPDATE ON Reservas FOR EACH ROW
BEGIN
  IF NEW.QuartoID <> OLD.QuartoID
     OR NEW.DataCheckIn <> OLD.DataCheckIn OR NEW.DataCheckOut <> OLD.DataCheckOut THEN
    DELETE FROM ReservaNoites WHERE ReservaID = OLD.ID;
    CALL _RegistarNoites(NEW.ID, NEW.QuartoID, NEW.DataCheckIn, NEW.DataCheckOut);
  END IF;
  -- If any new night conflicts, the failed statement also restores old nights.
END$$

CREATE TRIGGER QuartosAntesAtualizar
BEFORE UPDATE ON Quartos FOR EACH ROW
BEGIN
  DECLARE v_reserva INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_reserva = NULL;
  IF NEW.EstadoOperacional = 'Manutenção' AND OLD.EstadoOperacional <> 'Manutenção' THEN
    SELECT ReservaID INTO v_reserva
    FROM ReservaNoites
    WHERE QuartoID = OLD.ID AND Noite >= CURRENT_DATE()
    ORDER BY Noite LIMIT 1 FOR UPDATE;
    IF v_reserva IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room has a current or future booking; resolve it before maintenance.';
    END IF;
  END IF;
END$$

CREATE PROCEDURE RegistarReserva(
  IN p_ClienteID INT, IN p_QuartoID INT, IN p_FuncionarioID INT,
  IN p_DataCheckIn DATE, IN p_DataCheckOut DATE, IN p_TotalReserva DECIMAL(10,2)
)
MODIFIES SQL DATA
BEGIN
  INSERT INTO Reservas (ClienteID,QuartoID,FuncionarioID,DataCheckIn,DataCheckOut,TotalReserva)
  VALUES (p_ClienteID,p_QuartoID,p_FuncionarioID,p_DataCheckIn,p_DataCheckOut,p_TotalReserva);
END$$

CREATE PROCEDURE AtualizarCliente(
  IN p_ID INT, IN p_Nome VARCHAR(100), IN p_Email VARCHAR(100), IN p_Telefone VARCHAR(15)
)
MODIFIES SQL DATA
BEGIN
  DECLARE v_cliente INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_cliente = NULL;
  -- A locking current read sees the actual row, not a stale snapshot.
  SELECT ID INTO v_cliente FROM Clientes WHERE ID=p_ID FOR UPDATE;
  IF v_cliente IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer ID does not exist.';
  END IF;
  UPDATE Clientes SET Nome=p_Nome, Email=p_Email, Telefone=p_Telefone WHERE ID=p_ID;
  -- A no-op update on an existing customer is valid.
END$$

-- Sum the full stored amounts of each booking intersecting the half-open
-- reporting period. This is not a prorated revenue/occupancy calculation.
CREATE PROCEDURE TotalReservasPeriodo(IN p_Inicio DATE, IN p_Fim DATE)
READS SQL DATA
BEGIN
  IF p_Inicio IS NULL OR p_Fim IS NULL OR p_Inicio >= p_Fim THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Report period must have a start before its end.';
  END IF;
  SELECT COALESCE(SUM(TotalReserva),0.00) AS TotalReservas
  FROM Reservas
  WHERE DataCheckIn < p_Fim AND DataCheckOut > p_Inicio;
END$$

CREATE PROCEDURE RelatorioReservasQuartos(IN p_Inicio DATE, IN p_Fim DATE)
READS SQL DATA
BEGIN
  IF p_Inicio IS NULL OR p_Fim IS NULL OR p_Inicio >= p_Fim THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Report period must have a start before its end.';
  END IF;
  SELECT Q.ID AS QuartoID,Q.Numero,Q.Tipo,Q.Preco,Q.EstadoOperacional,
         COUNT(R.ID) AS QuantidadeReservas
  FROM Quartos Q
  JOIN Reservas R ON R.QuartoID=Q.ID
  WHERE R.DataCheckIn < p_Fim AND R.DataCheckOut > p_Inicio
  GROUP BY Q.ID,Q.Numero,Q.Tipo,Q.Preco,Q.EstadoOperacional
  ORDER BY Q.ID;
END$$

CREATE PROCEDURE QuartosDisponiveisPeriodo(IN p_Inicio DATE, IN p_Fim DATE)
READS SQL DATA
BEGIN
  IF p_Inicio IS NULL OR p_Fim IS NULL OR p_Inicio >= p_Fim THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Availability period must have a start before its end.';
  END IF;
  SELECT Q.ID,Q.Numero,Q.Tipo,Q.Preco
  FROM Quartos Q
  WHERE Q.EstadoOperacional='Operacional'
    AND NOT EXISTS (
      SELECT 1 FROM ReservaNoites N
      WHERE N.QuartoID=Q.ID AND N.Noite >= p_Inicio AND N.Noite < p_Fim
    )
  ORDER BY Q.Numero;
  -- This is a snapshot for display. Only an INSERT/UPDATE is authoritative
  -- because concurrent transactions may book a room between lookup and write.
END$$

DELIMITER ;

CREATE VIEW EstadoQuartoHoje AS
SELECT Q.ID,Q.Numero,Q.Tipo,Q.Preco,
  CASE
    WHEN Q.EstadoOperacional='Manutenção' THEN 'Manutenção'
    WHEN EXISTS (
      SELECT 1 FROM ReservaNoites N WHERE N.QuartoID=Q.ID AND N.Noite=CURRENT_DATE()
    ) THEN 'Ocupado'
    ELSE 'Disponível'
  END AS Estado
FROM Quartos Q;

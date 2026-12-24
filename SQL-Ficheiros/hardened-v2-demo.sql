-- Optional synthetic fixtures, only for a newly created empty HotelManagementV2.
-- The explicit IDs intentionally collide if the demo was already imported.
-- Never use this fixture script with a database containing real records.
USE HotelManagementV2;
START TRANSACTION;
INSERT INTO Clientes (ID,Nome,Email,Telefone) VALUES
  (1,'Demo Customer','customer@example.com','000000000'),
  (2,'Second Demo Customer','customer2@example.com','111111111');
INSERT INTO Funcionarios (ID,Nome,Posicao,Salario) VALUES
  (1,'Demo Employee','Reception',1200.00);
INSERT INTO Quartos (ID,Numero,Tipo,Preco,EstadoOperacional) VALUES
  (1,101,'Simples',100.00,'Operacional'),
  (2,102,'Duplo',150.00,'Operacional'),
  (3,103,'Simples',100.00,'Manutenção'),
  (4,104,'Simples',100.00,'Operacional'),
  (5,105,'Suite',300.00,'Operacional'),
  (6,106,'Duplo',150.00,'Operacional');
INSERT INTO Servicos (ID,Nome,Preco) VALUES
  (1,'Demo Breakfast',12.00),
  (2,'Demo Parking',10.00);
COMMIT;

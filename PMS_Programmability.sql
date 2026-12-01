/* =====================================================
   PMS - Views, Functions, Stored Procedures, Triggers
   Run AFTER PMS_Full_Setup.sql. Run the whole file (F5).
   Safe to re-run (CREATE OR ALTER / IF NOT EXISTS).
   ===================================================== */
USE PrisonManagementSystem;
GO

/* ---------- 0. Data fix: make cell/block capacities realistic ----------
   The synthetic load puts more inmates in some cells than their capacity,
   which would make the capacity trigger reject every new admission.
   This raises capacities so each cell has spare room.                    */
UPDATE c SET capacity = x.occ + 5
FROM Cell c
JOIN (SELECT cell_id, COUNT(*) AS occ
      FROM Cell_Assignment WHERE to_date IS NULL GROUP BY cell_id) x
  ON x.cell_id = c.cell_id
WHERE x.occ + 2 > c.capacity;

UPDATE b SET capacity = s.total
FROM Block b
JOIN (SELECT block_id, SUM(capacity) AS total FROM Cell GROUP BY block_id) s
  ON s.block_id = b.block_id;
GO

/* ---------- 1. Audit table (filled by triggers) ---------- */
IF OBJECT_ID('dbo.Inmate_Audit') IS NULL
CREATE TABLE dbo.Inmate_Audit (
    audit_id     INT IDENTITY(1,1) CONSTRAINT PK_Inmate_Audit PRIMARY KEY,
    inmate_id    INT          NOT NULL,
    action       VARCHAR(30)  NOT NULL,
    old_status   VARCHAR(20)  NULL,
    new_status   VARCHAR(20)  NULL,
    action_date  DATETIME     NOT NULL CONSTRAINT DF_Audit_date DEFAULT (GETDATE()),
    performed_by SYSNAME      NOT NULL CONSTRAINT DF_Audit_user DEFAULT (SUSER_SNAME())
);
GO

/* =====================  2. FUNCTIONS  ===================== */

-- Exact age in years from a date of birth
CREATE OR ALTER FUNCTION dbo.fn_InmateAge (@dob DATE)
RETURNS INT
AS
BEGIN
    RETURN DATEDIFF(YEAR, @dob, GETDATE())
         - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, @dob, GETDATE()), @dob) > CAST(GETDATE() AS DATE)
                THEN 1 ELSE 0 END;
END;
GO

-- Free beds left in a cell (NULL if the cell does not exist)
CREATE OR ALTER FUNCTION dbo.fn_CellFreeSpace (@cell_id INT)
RETURNS INT
AS
BEGIN
    RETURN (SELECT capacity FROM Cell WHERE cell_id = @cell_id)
         - (SELECT COUNT(*) FROM Cell_Assignment WHERE cell_id = @cell_id AND to_date IS NULL);
END;
GO

-- Table function: all visits of one inmate
CREATE OR ALTER FUNCTION dbo.fn_InmateVisits (@inmate_id INT)
RETURNS TABLE
AS
RETURN
(
    SELECT v.visit_id, v.visit_date, vi.name AS visitor, vi.relation, v.status
    FROM Visit v
    JOIN Visitor vi ON vi.visitor_id = v.visitor_id
    WHERE v.inmate_id = @inmate_id
);
GO

/* =====================  3. VIEWS  ===================== */

-- One row per inmate with current cell/block and age
CREATE OR ALTER VIEW dbo.v_inmate_overview AS
SELECT i.inmate_id, i.name, i.national_id, i.gender, i.status,
       dbo.fn_InmateAge(i.date_of_birth) AS age,
       i.admission_date, b.block_name, ce.cell_no
FROM Inmate i
LEFT JOIN Cell_Assignment ca ON ca.inmate_id = i.inmate_id AND ca.to_date IS NULL
LEFT JOIN Cell  ce ON ce.cell_id  = ca.cell_id
LEFT JOIN Block b  ON b.block_id  = ce.block_id;
GO

-- Occupancy of every block
CREATE OR ALTER VIEW dbo.v_block_occupancy AS
SELECT b.block_id, b.block_name, b.capacity,
       COUNT(ca.assignment_id) AS current_inmates,
       b.capacity - COUNT(ca.assignment_id) AS free_beds,
       CAST(100.0 * COUNT(ca.assignment_id) / b.capacity AS DECIMAL(5,1)) AS percent_full
FROM Block b
LEFT JOIN Cell ce            ON ce.block_id = b.block_id
LEFT JOIN Cell_Assignment ca ON ca.cell_id  = ce.cell_id AND ca.to_date IS NULL
GROUP BY b.block_id, b.block_name, b.capacity;
GO

-- Active inmates with their sentence and days left
CREATE OR ALTER VIEW dbo.v_release_schedule AS
SELECT i.inmate_id, i.name, s.start_date, s.term_months, s.release_date,
       DATEDIFF(DAY, CAST(GETDATE() AS DATE), s.release_date) AS days_left
FROM Sentence s
JOIN Case_File c ON c.case_id   = s.case_id
JOIN Inmate    i ON i.inmate_id = c.inmate_id
WHERE i.status = 'Active';
GO

/* =====================  4. STORED PROCEDURES  ===================== */

-- Admit a new inmate and place him/her in a cell (all-or-nothing)
CREATE OR ALTER PROCEDURE dbo.sp_AdmitInmate
    @name VARCHAR(100), @national_id VARCHAR(20), @dob DATE,
    @gender VARCHAR(6), @cell_id INT, @new_inmate_id INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF dbo.fn_CellFreeSpace(@cell_id) IS NULL
            THROW 50001, 'Cell does not exist.', 1;
        IF dbo.fn_CellFreeSpace(@cell_id) <= 0
            THROW 50002, 'Cell is full.', 1;

        BEGIN TRAN;
        INSERT INTO Inmate (name, national_id, date_of_birth, gender)
        VALUES (@name, @national_id, @dob, @gender);
        SET @new_inmate_id = SCOPE_IDENTITY();

        INSERT INTO Cell_Assignment (inmate_id, cell_id, from_date)
        VALUES (@new_inmate_id, @cell_id, CAST(GETDATE() AS DATE));
        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END;
GO

-- Move an active inmate to another cell
CREATE OR ALTER PROCEDURE dbo.sp_TransferInmate
    @inmate_id INT, @new_cell_id INT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM Inmate WHERE inmate_id = @inmate_id AND status = 'Active')
            THROW 50003, 'Inmate does not exist or is not active.', 1;
        IF EXISTS (SELECT 1 FROM Cell_Assignment
                   WHERE inmate_id = @inmate_id AND cell_id = @new_cell_id AND to_date IS NULL)
            THROW 50004, 'Inmate is already in that cell.', 1;
        IF ISNULL(dbo.fn_CellFreeSpace(@new_cell_id), 0) <= 0
            THROW 50005, 'Target cell does not exist or is full.', 1;

        BEGIN TRAN;
        UPDATE Cell_Assignment SET to_date = CAST(GETDATE() AS DATE)
        WHERE inmate_id = @inmate_id AND to_date IS NULL;

        INSERT INTO Cell_Assignment (inmate_id, cell_id, from_date)
        VALUES (@inmate_id, @new_cell_id, CAST(GETDATE() AS DATE));
        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END;
GO

-- Release an inmate (the status trigger frees the cell and writes the audit row)
CREATE OR ALTER PROCEDURE dbo.sp_ReleaseInmate
    @inmate_id INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM Inmate WHERE inmate_id = @inmate_id AND status = 'Active')
        THROW 50006, 'Inmate does not exist or is not active.', 1;
    UPDATE Inmate SET status = 'Released' WHERE inmate_id = @inmate_id;
END;
GO

-- Request a visit (starts as Pending)
CREATE OR ALTER PROCEDURE dbo.sp_ScheduleVisit
    @inmate_id INT, @visitor_id INT, @visit_date DATE, @new_visit_id INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO Visit (inmate_id, visitor_id, visit_date, status)
    VALUES (@inmate_id, @visitor_id, @visit_date, 'Pending');
    SET @new_visit_id = SCOPE_IDENTITY();
END;
GO

/* =====================  5. TRIGGERS  ===================== */

-- (a) When an inmate is added: write an audit record
CREATE OR ALTER TRIGGER dbo.trg_Inmate_AfterInsert
ON Inmate AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO Inmate_Audit (inmate_id, action, new_status)
    SELECT inmate_id, 'ADMITTED', status FROM inserted;
END;
GO

-- (b) When an inmate's status changes: audit it, and free the cell if he/she leaves
CREATE OR ALTER TRIGGER dbo.trg_Inmate_StatusChange
ON Inmate AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(status) RETURN;

    INSERT INTO Inmate_Audit (inmate_id, action, old_status, new_status)
    SELECT i.inmate_id, 'STATUS CHANGE', d.status, i.status
    FROM inserted i JOIN deleted d ON d.inmate_id = i.inmate_id
    WHERE i.status <> d.status;

    UPDATE ca SET to_date = CAST(GETDATE() AS DATE)
    FROM Cell_Assignment ca
    JOIN inserted i ON i.inmate_id = ca.inmate_id
    JOIN deleted  d ON d.inmate_id = i.inmate_id
    WHERE ca.to_date IS NULL
      AND i.status <> d.status
      AND i.status IN ('Released', 'Transferred', 'Deceased');
END;
GO

-- (c) A cell may never hold more inmates than its capacity,
--     and an inmate may only be in one cell at a time
CREATE OR ALTER TRIGGER dbo.trg_CellAssignment_Check
ON Cell_Assignment AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (
        SELECT 1
        FROM Cell c
        WHERE c.cell_id IN (SELECT cell_id FROM inserted WHERE to_date IS NULL)
          AND (SELECT COUNT(*) FROM Cell_Assignment a
               WHERE a.cell_id = c.cell_id AND a.to_date IS NULL) > c.capacity)
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 50010, 'Cell capacity exceeded.', 1;
    END;

    IF EXISTS (
        SELECT 1 FROM Cell_Assignment a
        WHERE a.inmate_id IN (SELECT inmate_id FROM inserted) AND a.to_date IS NULL
        GROUP BY a.inmate_id HAVING COUNT(*) > 1)
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 50011, 'Inmate already has an active cell assignment.', 1;
    END;
END;
GO

-- (d) Visits are only allowed for active inmates
CREATE OR ALTER TRIGGER dbo.trg_Visit_ActiveOnly
ON Visit AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted v JOIN Inmate i ON i.inmate_id = v.inmate_id
               WHERE i.status <> 'Active')
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 50020, 'Visits are only allowed for active inmates.', 1;
    END;
END;
GO

/* =====================  6. TRY IT OUT  ===================== */

-- Views and functions
SELECT TOP 10 * FROM dbo.v_inmate_overview ORDER BY name;
SELECT * FROM dbo.v_block_occupancy;
SELECT TOP 10 * FROM dbo.v_release_schedule ORDER BY days_left;
SELECT * FROM dbo.fn_InmateVisits(1);
GO

-- Admit a new inmate into the first cell that has room -> trigger writes an audit row
DECLARE @cell INT = (SELECT TOP 1 cell_id FROM Cell WHERE dbo.fn_CellFreeSpace(cell_id) > 0 ORDER BY cell_id);
DECLARE @new INT;
EXEC dbo.sp_AdmitInmate 'Test Inmate', '35202-9999999-9', '1990-01-01', 'Male', @cell, @new OUTPUT;
SELECT @new AS new_inmate_id;
SELECT * FROM Inmate_Audit WHERE inmate_id = @new;
GO

-- Release that inmate -> cell is freed, audit shows the status change
DECLARE @id INT = (SELECT inmate_id FROM Inmate WHERE national_id = '35202-9999999-9');
EXEC dbo.sp_ReleaseInmate @id;
SELECT * FROM Inmate_Audit WHERE inmate_id = @id;
GO

-- The visit trigger should reject a visit for a released inmate
BEGIN TRY
    DECLARE @rel INT = (SELECT TOP 1 inmate_id FROM Inmate WHERE status = 'Released');
    INSERT INTO Visit (inmate_id, visitor_id, visit_date, status) VALUES (@rel, 1, GETDATE(), 'Pending');
END TRY
BEGIN CATCH
    SELECT ERROR_MESSAGE() AS expected_error;   -- "Visits are only allowed for active inmates."
END CATCH;
GO

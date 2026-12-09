/*
    Alter_EmployeeMovementRequest_AddSeatAllot_20261201.sql

    Employee Movement: BGT seat allotment at HR Head approval (no longer blocks the approval).
    Adds 6 NULLABLE columns to dbo.tblEmployeeMovementRequest. ADD-only and re-runnable:
    nothing is dropped, deleted, truncated or updated; existing rows keep NULL (= "-" on the page).

      SeatAllotStatus    'ALLOTTED' | 'EXCESS' | 'NOT REQUIRED'
      SeatAllotNo        BGT seat number allotted (BGTSEATMaster.SEAT_MASTER_NO)
      SeatAllotOn / SeatAllotBy
      SeatAllotRemarks   why (budget / occupied numbers, exemption, ...)
      SeatAssignmentId   the BGTSEATAssignment row inserted for the allotted seat

    No triggers on this table (checked dev + prod 01-Dec-2026), so no EF HasTrigger impact.
    ORDER: run this BEFORE deploying the backend build that uses these columns.

    Applied: DEV 01-Dec-2026   PROD 01-Dec-2026 (6 columns verified from a new session, 126 rows untouched)
*/
SET XACT_ABORT ON;
BEGIN TRAN;

IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'SeatAllotStatus') IS NULL
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD SeatAllotStatus NVARCHAR(20) NULL;
IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'SeatAllotNo') IS NULL
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD SeatAllotNo VARCHAR(50) NULL;
IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'SeatAllotOn') IS NULL
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD SeatAllotOn DATETIME NULL;
IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'SeatAllotBy') IS NULL
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD SeatAllotBy NVARCHAR(50) NULL;
IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'SeatAllotRemarks') IS NULL
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD SeatAllotRemarks NVARCHAR(500) NULL;
IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'SeatAssignmentId') IS NULL
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD SeatAssignmentId INT NULL;

COMMIT;

SELECT name, TYPE_NAME(user_type_id) AS type, max_length, is_nullable
FROM sys.columns
WHERE object_id = OBJECT_ID('dbo.tblEmployeeMovementRequest')
  AND name IN ('SeatAllotStatus','SeatAllotNo','SeatAllotOn','SeatAllotBy','SeatAllotRemarks','SeatAssignmentId');
GO

/* ROLLBACK (only if needed; the columns hold no data before the new build runs):
   ALTER TABLE dbo.tblEmployeeMovementRequest DROP COLUMN SeatAllotStatus, SeatAllotNo, SeatAllotOn,
         SeatAllotBy, SeatAllotRemarks, SeatAssignmentId;
*/

/*
    Alter_EmployeeMovement_TransferType_20261014.sql

    Location changes in Employee Movement are PERMANENT or TEMPORARY.
      PERMANENT : Apply updates tblEmployee.LocationId (as before).
      TEMPORARY : Apply inserts an AssignLocationHistory row (EffectiveDate .. TempToDate,
                  TemporaryTransfer = 1, pre-approved) -- the same table login / geofence
                  already read for temporary postings; tblEmployee.LocationId stays the home store.

    SAFETY
        ADD COLUMN only (guarded). Existing requests are treated as PERMANENT (NULL = PERMANENT).
        No UPDATE / DELETE / TRUNCATE / DROP.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'LocationTransferType') IS NULL
BEGIN
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD LocationTransferType varchar(10) NULL;  -- PERMANENT | TEMPORARY
    PRINT 'Added LocationTransferType.';
END

IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'TempToDate') IS NULL
BEGIN
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD TempToDate date NULL;
    PRINT 'Added TempToDate.';
END

IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'AssignLocationHistoryId') IS NULL
BEGIN
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD AssignLocationHistoryId int NULL;      -- row created by a TEMPORARY apply
    PRINT 'Added AssignLocationHistoryId.';
END
GO

SELECT name, TYPE_NAME(system_type_id) AS type, is_nullable
FROM sys.columns
WHERE object_id = OBJECT_ID('dbo.tblEmployeeMovementRequest')
  AND name IN ('LocationTransferType', 'TempToDate', 'AssignLocationHistoryId');

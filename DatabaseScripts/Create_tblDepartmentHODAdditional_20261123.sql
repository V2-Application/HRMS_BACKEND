/*
    PROD: APPLIED 25-Nov-2026 10:35 on 192.168.151.28\hrms / HRMS (verified from prod; create-only, nothing existing changed).
    Create_tblDepartmentHODAdditional_20261123.sql

    Employee Movement -- the HR department can have up to 3 HODs.

    HOD 1 stays in dbo.tblDepartmentHOD exactly as today (its unique index
    UX_tblDepartmentHOD_ActiveDept allows one active HOD per department, so that table is NOT
    changed). HOD 2 and HOD 3 go into this NEW table. The backend lets ANY ONE of the 3 approve a
    Head Office "Transferring HOD" / "Receiving HOD" level, and only allows HOD 2 / 3 for the HR
    department.

    CREATE only -- no existing table, index, procedure or data is touched. Safe to re-run (it
    stops if the table already exists). The backend only reads this table when it exists, so the
    backend can be deployed before or after this script.

    ROLLBACK (only this new table, and only if nothing should be kept in it)
        DROP TABLE dbo.tblDepartmentHODAdditional;
*/
SET NOCOUNT ON;

IF OBJECT_ID('dbo.tblDepartmentHODAdditional', 'U') IS NOT NULL
BEGIN
    PRINT 'dbo.tblDepartmentHODAdditional already exists -- nothing changed.';
    RETURN;
END

CREATE TABLE dbo.tblDepartmentHODAdditional
(
    Id           INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblDepartmentHODAdditional PRIMARY KEY,
    DepartmentId INT          NOT NULL,
    Slot         TINYINT      NOT NULL CONSTRAINT CK_tblDepartmentHODAdditional_Slot CHECK (Slot IN (2, 3)),
    HODEcode     VARCHAR(50)  NOT NULL,
    IsActive     BIT          NOT NULL CONSTRAINT DF_tblDepartmentHODAdditional_IsActive DEFAULT (1),
    CreatedOn    DATETIME     NOT NULL CONSTRAINT DF_tblDepartmentHODAdditional_CreatedOn DEFAULT (GETDATE()),
    CreatedBy    VARCHAR(50)  NULL,
    UpdatedOn    DATETIME     NULL,
    UpdatedBy    VARCHAR(50)  NULL
);

-- one active HOD per department per slot (HOD 2, HOD 3)
CREATE UNIQUE INDEX UX_tblDepartmentHODAdditional_ActiveSlot
    ON dbo.tblDepartmentHODAdditional (DepartmentId, Slot) WHERE IsActive = 1;

PRINT 'dbo.tblDepartmentHODAdditional created.';

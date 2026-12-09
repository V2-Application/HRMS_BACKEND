/*
    Alter_AttendanceRecord_AddEmployeeRemarks_20261124.sql

    Geofence Clock In / Clock Out: the employee must now type a remark on submit.

    Why a NEW column (and not AttendanceRecord.Remarks):
        AttendanceRecord.Remarks already holds the APPROVER's remark -- usp_ApproveGeoAttendance
        overwrites it when the manager / master approves or rejects (prod 24-Nov-2026: 118,604 of
        193,863 rows carry approver text such as "Ok approved"). Writing the employee's remark
        there would be lost at approval, so it gets its own column.

    What this does
        ADD only: one NULLable column. Metadata-only change on SQL Server (instant, no row rewrite,
        no lock beyond a brief schema lock). No data changed, nothing dropped, no procedure altered.
        sp_InsertAttendanceRecord is NOT changed -- the API fills the column with an UPDATE by the
        new punch Id right after the proc returns it.

    Order: safe to run before or after the backend deploy. The API checks the column exists
        (COL_LENGTH) before writing / reading it; until this runs, remarks are simply not stored.
        No triggers on AttendanceRecord, and the column is not mapped in EF, so no HasTrigger /
        model change is needed.

    Applied: DEV (192.168.151.27\KARMA) 24-Nov-2026.
             PROD (192.168.151.28\hrms / HRMS) 25-Nov-2026 10:35 -- verified: column present, 194,076 rows unchanged.
*/

IF COL_LENGTH('dbo.AttendanceRecord', 'EmployeeRemarks') IS NULL
BEGIN
    ALTER TABLE dbo.AttendanceRecord ADD EmployeeRemarks NVARCHAR(500) NULL;
    PRINT 'Added dbo.AttendanceRecord.EmployeeRemarks';
END
ELSE
    PRINT 'dbo.AttendanceRecord.EmployeeRemarks already exists - nothing to do';
GO

/* verification */
SELECT c.name, t.name AS type_name, c.max_length, c.is_nullable
FROM sys.columns c JOIN sys.types t ON t.user_type_id = c.user_type_id
WHERE c.object_id = OBJECT_ID('dbo.AttendanceRecord') AND c.name = 'EmployeeRemarks';

/* ROLLBACK (only if ever needed; removes the employee remarks typed since):
ALTER TABLE dbo.AttendanceRecord DROP COLUMN EmployeeRemarks;
*/

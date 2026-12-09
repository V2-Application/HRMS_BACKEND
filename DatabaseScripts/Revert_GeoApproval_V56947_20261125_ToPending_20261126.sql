/*
    Revert_GeoApproval_V56947_20261125_ToPending_20261126.sql

    Requested 26-Nov-2026: put V56947 (AMARJEET CHAUHAN, EmployeeId 150080) geofence request for
    25-Nov-2026 back to PENDING.

    BEFORE (prod, 26-Nov-2026):
      GeoAttendanceApproval Id 139670: Manager/Master/Final = 1 (Approved) by 150171 on
          2026-11-25 10:31:20, remarks 'OK APPROVED'
      AttendanceRecord Id 199537 (1 punch): StatusId 1, Remarks 'OK APPROVED', LastUpdatedBy 150171

    AFTER: same rows, statuses 4 (Pending), approver / date / remarks cleared -- exactly how a
      never-actioned request looks. Nothing deleted. Guard: exactly 1 + 1 rows, else rollback.
*/
SET XACT_ABORT ON;
BEGIN TRAN;

UPDATE dbo.GeoAttendanceApproval
SET ManagerApprovalStatusId = 4, ManagerApproverId = NULL, ManagerApprovalOn = NULL, ManagerRemarks = NULL,
    MasterApprovalStatusId  = 4, MasterApproverId  = NULL, MasterApprovalOn  = NULL, MasterRemarks  = NULL,
    FinalStatusId = 4, LastUpdatedOn = SYSUTCDATETIME()
WHERE Id = 139670 AND EmployeeId = 150080 AND PunchDate = '2026-11-25' AND FinalStatusId = 1;
DECLARE @g INT = @@ROWCOUNT;

UPDATE dbo.AttendanceRecord
SET StatusId = 4, Remarks = NULL, LastUpdatedBy = 'Reverted to pending 26-Nov (HR request)', LastUpdatedOn = SYSUTCDATETIME()
WHERE EmployeeId = 150080 AND CONVERT(DATE, PunchTimeUtc) = '2026-11-25' AND StatusId = 1;
DECLARE @a INT = @@ROWCOUNT;

IF @g = 1 AND @a = 1
BEGIN
    COMMIT; PRINT 'Committed: 1 approval row + 1 punch set to Pending';
END
ELSE
BEGIN
    ROLLBACK; PRINT CONCAT('Rolled back - unexpected counts: approval=', @g, ' punches=', @a);
END
GO

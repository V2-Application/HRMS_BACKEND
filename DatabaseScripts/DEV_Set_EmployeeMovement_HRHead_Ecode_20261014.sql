/*
    DEV_Set_EmployeeMovement_HRHead_Ecode_20261014.sql   -- DEV ONLY (192.168.151.27\KARMA)

    HR Head step of Employee Movement -> named approver V21447 (RAJNEESH SHARMA), as set by the user 14-Oct-2026.
    No dev user holds the HR-HEAD role, so the step needs a named approver to be testable.
    Other steps unchanged: RELEASE = current RM, ACCEPT = new RM, HRBP / APPLY = role HR.

    To go back to the role:  UPDATE dbo.tblEmployeeMovementStepConfig SET ApproverType = 'ROLE', ApproverEcode = NULL WHERE StepCode = 'HR_HEAD';
    SAFETY: UPDATE of one row in this module's own config table. No DELETE / TRUNCATE.
*/
SET NOCOUNT ON;
IF @@SERVERNAME NOT LIKE '%KARMA%' BEGIN RAISERROR('DEV only.', 16, 1); RETURN; END

UPDATE dbo.tblEmployeeMovementStepConfig SET ApproverType = 'ECODE', ApproverEcode = 'V21447' WHERE StepCode = 'HR_HEAD';
PRINT 'HR_HEAD step -> V21447.';

SELECT c.StepNo, c.StepCode, c.ApproverType, c.RoleName, c.ApproverEcode, e.[FULL NAME] AS ApproverName, e.IsActive
FROM dbo.tblEmployeeMovementStepConfig c
LEFT JOIN dbo.tblEmployee e ON e.Ecode = c.ApproverEcode
ORDER BY c.StepNo;

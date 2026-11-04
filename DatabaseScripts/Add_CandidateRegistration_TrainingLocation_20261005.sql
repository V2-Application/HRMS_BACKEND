/*
    Add_CandidateRegistration_TrainingLocation_20261005.sql

    V2 Pathshala registration form -- "Training Preferred Location" section.

    The reference form (REGISTRATION FORM FOR STORE CANDIDATES.docx) replaces the
    old "Preferred Learning Mode" question with three location fields:

        State: ______   City: ______   Locality (If Any): ______

    WHAT THIS DOES
        Adds three NULLable columns to dbo.tblCandidateRegistration.

    WHAT THIS DELIBERATELY DOES NOT DO
        It does NOT drop ModeOfTraining or PreferredLearningMode. Both are
        populated on all 330 prod rows, so dropping them would destroy real
        submissions. The form simply stops asking for them; the columns stay,
        the listing and the Excel export keep showing them for historic rows,
        and new rows leave them NULL.

        No DELETE, no TRUNCATE, no change to any existing procedure.

    Idempotent: safe to run more than once.
*/

SET NOCOUNT ON;
GO

IF OBJECT_ID('dbo.tblCandidateRegistration') IS NULL
BEGIN
    RAISERROR('dbo.tblCandidateRegistration does not exist on this server. Nothing to do.', 16, 1);
    RETURN;
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns
               WHERE object_id = OBJECT_ID('dbo.tblCandidateRegistration')
                 AND name = 'TrainingState')
BEGIN
    ALTER TABLE dbo.tblCandidateRegistration ADD TrainingState nvarchar(100) NULL;
    PRINT 'Added TrainingState.';
END
ELSE PRINT 'TrainingState already exists -- skipped.';
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns
               WHERE object_id = OBJECT_ID('dbo.tblCandidateRegistration')
                 AND name = 'TrainingCity')
BEGIN
    ALTER TABLE dbo.tblCandidateRegistration ADD TrainingCity nvarchar(200) NULL;
    PRINT 'Added TrainingCity.';
END
ELSE PRINT 'TrainingCity already exists -- skipped.';
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns
               WHERE object_id = OBJECT_ID('dbo.tblCandidateRegistration')
                 AND name = 'TrainingLocality')
BEGIN
    ALTER TABLE dbo.tblCandidateRegistration ADD TrainingLocality nvarchar(400) NULL;
    PRINT 'Added TrainingLocality.';
END
ELSE PRINT 'TrainingLocality already exists -- skipped.';
GO

-- Verification: the three new columns plus the two retained legacy ones.
SELECT  c.name AS ColumnName,
        t.name AS DataType,
        c.max_length,
        c.is_nullable
FROM sys.columns c
JOIN sys.types   t ON t.user_type_id = c.user_type_id
WHERE c.object_id = OBJECT_ID('dbo.tblCandidateRegistration')
  AND c.name IN ('TrainingState','TrainingCity','TrainingLocality',
                 'ModeOfTraining','PreferredLearningMode')
ORDER BY c.column_id;
GO

-- Row count must be unchanged by this script.
SELECT TotalRows = COUNT(*) FROM dbo.tblCandidateRegistration;
GO

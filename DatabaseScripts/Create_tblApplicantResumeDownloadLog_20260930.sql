/* Audit trail for bulk applicant-resume (CV) downloads
   ---------------------------------------------------------------------------
   WHY
     api/Applicant/DownloadResumesZip streams candidate CVs in ~500 MB parts and
     records NOTHING: the endpoint only reads, dbo.AuditLog captures row CHANGES
     so a download never reaches it, and nlog.config writes to console only with
     file logging switched off. Asked on 2026-09-30 "when was the bulk CV
     downloaded and by whom", the honest answer was that prod cannot say.

     This table closes that gap going forward. It cannot recover past downloads;
     for those the only source is the web server's IIS W3C logs.

   ADDITIVE ONLY. Creates one new table plus its indexes. No existing table,
   column, constraint, index or procedure is altered, dropped or truncated, and
   no row anywhere is deleted or updated.

   One row is written per PART actually streamed, so a 6.4 GB download that
   comes down in 13 parts leaves 13 rows sharing a near-identical timestamp.
   That is deliberate: a part that failed and was retried is then visible.
   ---------------------------------------------------------------------------*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.tblApplicantResumeDownloadLog') IS NOT NULL
BEGIN
    PRINT 'dbo.tblApplicantResumeDownloadLog already exists - nothing to do.';
    RETURN;
END

CREATE TABLE dbo.tblApplicantResumeDownloadLog
(
    DownloadLogId   bigint        IDENTITY(1,1) NOT NULL
        CONSTRAINT PK_tblApplicantResumeDownloadLog PRIMARY KEY CLUSTERED,

    -- WHEN. Server local time, to match every other timestamp in this database.
    DownloadedOn    datetime      NOT NULL
        CONSTRAINT DF_tblApplicantResumeDownloadLog_DownloadedOn DEFAULT (GETDATE()),

    -- WHO. Ecode is denormalised on purpose: an audit row must still name the
    -- person years later even if the employee row is edited or deactivated.
    EmployeeId      bigint        NULL,
    Ecode           varchar(20)   NULL,
    EmployeeName    nvarchar(100) NULL,
    RoleName        nvarchar(100) NULL,

    -- WHAT came down.
    PartNumber      int           NULL,
    PartCount       int           NULL,
    FilesWritten    int           NULL,
    FilesMissing    int           NULL,
    BytesWritten    bigint        NULL,
    ZipFileName     nvarchar(260) NULL,

    -- WHICH applicants: the filters in force, so the scope is reproducible.
    FilterFromDate  date          NULL,
    FilterToDate    date          NULL,
    FilterAllDates  bit           NULL,
    FilterStatusId  int           NULL,
    FilterSearch    nvarchar(200) NULL,

    -- FROM WHERE.
    IpAddress       varchar(64)   NULL,
    UserAgent       nvarchar(512) NULL
);

CREATE INDEX IX_ApplicantResumeDownloadLog_DownloadedOn
    ON dbo.tblApplicantResumeDownloadLog (DownloadedOn DESC);

CREATE INDEX IX_ApplicantResumeDownloadLog_Ecode
    ON dbo.tblApplicantResumeDownloadLog (Ecode, DownloadedOn DESC);

PRINT 'created dbo.tblApplicantResumeDownloadLog + 2 indexes';

/* Who downloaded CVs, most recent first:

   SELECT DownloadedOn, Ecode, EmployeeName, RoleName,
          PartNumber, PartCount, FilesWritten,
          SizeMB = CAST(BytesWritten / 1048576.0 AS decimal(10,1)),
          FilterFromDate, FilterToDate, FilterAllDates, FilterSearch, IpAddress
   FROM dbo.tblApplicantResumeDownloadLog WITH (NOLOCK)
   ORDER BY DownloadedOn DESC;

   Grouped into one line per download session:

   SELECT Ecode, EmployeeName,
          StartedAt = MIN(DownloadedOn), FinishedAt = MAX(DownloadedOn),
          Parts = COUNT(*), Files = SUM(FilesWritten),
          TotalMB = CAST(SUM(BytesWritten) / 1048576.0 AS decimal(12,1))
   FROM dbo.tblApplicantResumeDownloadLog WITH (NOLOCK)
   GROUP BY Ecode, EmployeeName, CAST(DownloadedOn AS date)
   ORDER BY StartedAt DESC;
*/

/* =====================================================================
   NOC Review module (09-Dec-2026)
   HR uploads an Excel of separated employees + NOC attachment link. Each upload is a batch;
   every row is checked by Claude (vision) against the employee's details and then confirmed
   or corrected by HR. Report = Excel export of a batch.

   CREATE-only, re-runnable (guarded by OBJECT_ID). Touches no existing table.
   Apply: DEV first (192.168.151.27\KARMA), PROD only after testing.
   STATUS: APPLIED on DEV 09-Dec-2026. APPLIED on PROD 09-Dec-2026 (on request); verified 51/6 columns.
   ===================================================================== */
SET XACT_ABORT ON;
BEGIN TRAN;

IF OBJECT_ID('dbo.NocReviewBatch','U') IS NULL
CREATE TABLE dbo.NocReviewBatch
(
    BatchId      INT IDENTITY(1,1) PRIMARY KEY,
    FileName     NVARCHAR(260) NOT NULL,
    TotalRows    INT NOT NULL DEFAULT 0,
    UploadedBy   NVARCHAR(50)  NULL,      -- EmployeeId of the uploader
    UploadedOn   DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME(),
    IsDeleted    BIT           NOT NULL DEFAULT 0
);

IF OBJECT_ID('dbo.NocReviewItem','U') IS NULL
CREATE TABLE dbo.NocReviewItem
(
    ItemId            INT IDENTITY(1,1) PRIMARY KEY,
    BatchId           INT NOT NULL REFERENCES dbo.NocReviewBatch(BatchId),
    RowNo             INT NOT NULL,                  -- row number in the uploaded sheet
    -- expected details (sheet value, else employee master)
    Ecode             NVARCHAR(50)   NOT NULL,
    EmployeeName      NVARCHAR(200)  NULL,
    Department        NVARCHAR(200)  NULL,
    Designation       NVARCHAR(200)  NULL,
    StoreCode         NVARCHAR(50)   NULL,
    Location          NVARCHAR(200)  NULL,
    DateOfLeaving     DATE           NULL,
    AttachmentUrl     NVARCHAR(1000) NULL,
    SheetRowJson      NVARCHAR(MAX)  NULL,           -- the full original row, for the report

    -- AI check
    AiState           NVARCHAR(20)  NOT NULL DEFAULT 'Pending',  -- Pending / Queued / Done / Error
    AiStatus          NVARCHAR(30)  NULL,   -- Valid / Incomplete / Mismatch / Dues Pending / Wrong Document / Unreadable
    IsNocForm         BIT           NULL,
    EcodeMatch        NVARCHAR(20)  NULL,   -- match / mismatch / not_found
    NameMatch         NVARCHAR(20)  NULL,
    DepartmentMatch   NVARCHAR(20)  NULL,
    DesignationMatch  NVARCHAR(20)  NULL,
    DolMatch          NVARCHAR(20)  NULL,   -- relieving / last working date vs expected DOL
    StoreMgrSigned    BIT           NULL,   -- sign-off rows of the V2 NO DUES / CLEARANCE FORM
    AccountsSigned    BIT           NULL,
    LpSigned          BIT           NULL,
    LobmSigned        BIT           NULL,
    NoDuesAllRows     NVARCHAR(20)  NULL,   -- yes / partial / no
    DuesPending       BIT           NULL,
    SignaturesPresent NVARCHAR(20)  NULL,   -- yes (SM + LP) / partial / no
    SignatureCount    INT           NULL,
    StoreStampPresent BIT           NULL,
    LpStampPresent    BIT           NULL,
    StampCount        INT           NULL,
    StampPresent      BIT           NULL,
    HandoverFilled    NVARCHAR(20)  NULL,   -- yes / no
    ExtractedEcode    NVARCHAR(50)  NULL,
    ExtractedName     NVARCHAR(200) NULL,
    ExtractedDept     NVARCHAR(200) NULL,
    ExtractedDesg     NVARCHAR(200) NULL,
    ExtractedDoj      NVARCHAR(30)  NULL,
    ExtractedResignDate  NVARCHAR(30) NULL,
    ExtractedLastWorking NVARCHAR(30) NULL,
    ExtractedRelieving   NVARCHAR(30) NULL,
    AiRemarks         NVARCHAR(2000) NULL,
    AiError           NVARCHAR(1000) NULL,
    AiModel           NVARCHAR(50)  NULL,
    AiInputTokens     INT           NULL,
    AiOutputTokens    INT           NULL,
    AiReviewedOn      DATETIME2     NULL,

    -- HR confirmation (final)
    FinalStatus       NVARCHAR(30)  NULL,   -- set by HR; NULL = not yet confirmed
    HrRemarks         NVARCHAR(1000) NULL,
    ReviewedBy        NVARCHAR(50)  NULL,
    ReviewedOn        DATETIME2     NULL
);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_NocReviewItem_Batch')
    CREATE INDEX IX_NocReviewItem_Batch ON dbo.NocReviewItem(BatchId, AiState) INCLUDE (FinalStatus, AiStatus, Ecode);

COMMIT;

SELECT OBJECT_ID('dbo.NocReviewBatch') AS BatchTable, OBJECT_ID('dbo.NocReviewItem') AS ItemTable;
GO

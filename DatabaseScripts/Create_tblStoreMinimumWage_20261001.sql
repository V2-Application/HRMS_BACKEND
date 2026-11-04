/* Store-wise minimum wage, for the Generate Offer Letter page
   ---------------------------------------------------------------------------
   WHY A NEW TABLE
     The offer-letter salary structure (Salary_Calculator_MW_v3_Basic50.xlsx)
     raises Basic to the store's minimum wage. The only minimum-wage data in
     the database is dbo.StateMasterWithMinWages, which is STATE-wise, and the
     sheet is STORE-wise -- and it genuinely differs inside a state, e.g. in
     Uttar Pradesh: Sitapur 12,356 but Varanasi-2 13,006. A state lookup cannot
     reproduce the sheet, so the store list has to live somewhere.

   ADDITIVE ONLY. Creates one new table and fills it. No existing table,
   column, index, constraint or procedure is altered or dropped, nothing is
   deleted or truncated, and dbo.StateMasterWithMinWages is not touched.

   Re-runnable: if the table already exists this script leaves it alone.
   Rows are loaded separately (SqlBulkCopy) from the sheet's
   "Store-wise MW Structure" tab -- 586 stores, 28 states, MW 5,280 to 18,456.
   ---------------------------------------------------------------------------*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.tblStoreMinimumWage') IS NOT NULL
BEGIN
    PRINT 'dbo.tblStoreMinimumWage already exists - leaving it as it is.';
    RETURN;
END

CREATE TABLE dbo.tblStoreMinimumWage
(
    StoreMinWageId int           IDENTITY(1,1) NOT NULL
        CONSTRAINT PK_tblStoreMinimumWage PRIMARY KEY CLUSTERED,

    StCode         varchar(10)   NOT NULL,
    StoreName      nvarchar(200) NULL,
    ShortName      nvarchar(200) NULL,
    StateName      nvarchar(100) NULL,

    -- OLD / CLOSED / NEW as the sheet records it. Closed stores are kept so an
    -- older offer can still be reproduced; the API filters them out.
    [Status]       varchar(20)   NULL,

    MinWage        decimal(18,2) NOT NULL
        CONSTRAINT CK_tblStoreMinimumWage_MinWage CHECK (MinWage >= 0),

    CreatedOn      datetime      NOT NULL
        CONSTRAINT DF_tblStoreMinimumWage_CreatedOn DEFAULT (GETDATE()),
    CreatedBy      nvarchar(100) NULL,
    UpdatedOn      datetime      NULL,
    UpdatedBy      nvarchar(100) NULL
);

-- One row per store: the page looks the wage up by code, so a duplicate would
-- make the answer depend on row order.
CREATE UNIQUE INDEX UX_tblStoreMinimumWage_StCode
    ON dbo.tblStoreMinimumWage (StCode);

PRINT 'created dbo.tblStoreMinimumWage';

/* Check what loaded:

   SELECT Stores = COUNT(*), States = COUNT(DISTINCT StateName),
          MinMW = MIN(MinWage), MaxMW = MAX(MinWage)
   FROM dbo.tblStoreMinimumWage;

   SELECT StCode, StoreName, StateName, [Status], MinWage
   FROM dbo.tblStoreMinimumWage
   WHERE StCode IN ('HD22','HB05','HN60')      -- the sheet's test-case stores
   ORDER BY StCode;                            -- expect 18456 / 11336 / 5280
*/

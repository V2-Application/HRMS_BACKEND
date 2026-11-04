/* Supporting index for the store-wise attendance API (api/StoreAttendance)
   ---------------------------------------------------------------------------
   OPTIONAL BUT STRONGLY RECOMMENDED. The API works without it; it will just be
   slow on prod and will get slower as the table grows.

   The problem: every existing index on
   dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test leads with ECode --

       IX_Target_ECode_Date       (ECode, AttendanceDate)
       IX_Attendance_Ecode_Date   (ECode, AttendanceDate)
       IX_punch_ECode_Date_incWM  (ECode, AttendanceDate)

   ...so nothing supports a query that filters by DATE RANGE and STORE without
   naming an ECode, which is exactly what this API does. On prod the table holds
   ~27.7M rows across 810 stores (~68,000 rows per day), so a single-day pan-India
   request scans the whole table, and the ORDER BY then sorts the entire matched
   set before OFFSET/FETCH can take a page.

   This index is keyed to match both the WHERE and the ORDER BY
   (AttendanceDate, STCode, ECode, EmployeeId), so:
     - the date/store filter becomes a range seek instead of a full scan
     - COUNT_BIG(*) (the IncludeTotal=true path) is answered from the index alone
     - the ORDER BY is satisfied by the index order, removing the sort

   Deliberately NO INCLUDE list: covering all 42 columns would roughly double the
   table's storage. Page reads fall back to key lookups, which is cheap because a
   page is capped at 5,000 rows.

   ---------------------------------------------------------------------------
   BEFORE RUNNING ON PROD -- please read:

   * This ADDS an index. It drops nothing, truncates nothing, and alters no
     existing index, constraint or stored procedure.
   * Creating it on 27.7M rows takes minutes and, without Enterprise ONLINE=ON,
     holds a shared lock that blocks writes to this table for the duration. The
     attendance merge job (usp_MergeMonthlyPunchesRange_Optimized) writes here,
     so run it OUTSIDE the nightly merge window.
   * Expect roughly 1.0-1.3 GB of additional space plus room to sort during the
     build. Check free space first.
   * If this SQL Server edition supports it, uncomment the ONLINE = ON option to
     avoid blocking.
*/
SET NOCOUNT ON;

IF NOT EXISTS (
    SELECT 1 FROM sys.indexes
    WHERE object_id = OBJECT_ID('dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test')
      AND name = 'IX_punch_Date_STCode_ECode')
BEGIN
    PRINT 'creating IX_punch_Date_STCode_ECode ...';

    CREATE NONCLUSTERED INDEX IX_punch_Date_STCode_ECode
        ON dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test
           (AttendanceDate, STCode, ECode, EmployeeId)
        WITH (SORT_IN_TEMPDB = ON, DATA_COMPRESSION = PAGE /*, ONLINE = ON */);

    PRINT 'created IX_punch_Date_STCode_ECode';
END
ELSE
    PRINT 'IX_punch_Date_STCode_ECode already present - nothing to do';
GO

/* ------------------------------------------------------------------ verify */
SELECT i.name AS IndexName,
       i.type_desc,
       STUFF((SELECT ', ' + c.name
              FROM sys.index_columns ic
              JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
              WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0
              ORDER BY ic.key_ordinal
              FOR XML PATH('')), 1, 2, '') AS KeyColumns,
       p.rows AS ApproxRows,
       CAST(SUM(a.total_pages) * 8.0 / 1024 AS decimal(10,1)) AS SizeMB
FROM sys.indexes i
JOIN sys.partitions p  ON p.object_id = i.object_id AND p.index_id = i.index_id
JOIN sys.allocation_units a ON a.container_id = p.partition_id
WHERE i.object_id = OBJECT_ID('dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test')
  AND i.type > 0
GROUP BY i.name, i.type_desc, i.object_id, i.index_id, p.rows
ORDER BY i.name;

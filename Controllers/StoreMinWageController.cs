using System.Data;
using HRMSAPI.Data;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;

namespace HRMSAPI.Controllers
{
    /// <summary>
    /// Store-wise minimum wages for the Generate Offer Letter page.
    ///
    /// WHY THIS IS SEPARATE FROM MinWageController
    ///   MinWageController is gated by RequirePageAccess("/salary/min-wages"), a page
    ///   the recruitment team does not hold, and its validate endpoint resolves the
    ///   wage through tblLocation.StateIdForMinWage -> StateMasterWithMinWages, which
    ///   is STATE-wise (29 rows). The offer-letter structure needs the STORE-wise
    ///   figures from Salary_Calculator_MW_v3_Basic50.xlsx, which vary WITHIN a state
    ///   -- Uttar Pradesh alone has Sitapur at 12,356 and Varanasi-2 at 13,006. A
    ///   29-row state table cannot express that, so the figures live in their own
    ///   table and are read here.
    ///
    ///   Nothing in MinWageController, IMinWageService, StateMasterWithMinWages or
    ///   tblLocation is changed; the existing salary min-wage screen is untouched.
    /// </summary>
    [ApiController]
    [Route("api/[controller]")]
    [Authorize]
    public class StoreMinWageController : ControllerBase
    {
        private readonly HRMSContext _context;
        private readonly ILogger<StoreMinWageController> _logger;

        public StoreMinWageController(HRMSContext context, ILogger<StoreMinWageController> logger)
        {
            _context = context;
            _logger = logger;
        }

        /// <summary>
        /// GET api/StoreMinWage/stores — every store with a minimum wage, for the
        /// offer-letter store picker. Closed stores are excluded by default; pass
        /// includeClosed=true to get them (an old offer may need reproducing).
        /// </summary>
        [HttpGet("stores")]
        public async Task<IActionResult> GetStores([FromQuery] bool includeClosed = false,
                                                   CancellationToken cancellationToken = default)
        {
            try
            {
                // The table is created per environment (DatabaseScripts/
                // Create_tblStoreMinimumWage_20261001.sql). Where it has not been
                // applied yet this returns an empty list rather than a 500, so the
                // page degrades to "no stores" instead of failing outright.
                // EVERY store code, from BOTH sides, because neither is complete:
                //   * tblLocation holds codes the wage sheet omits -- head office
                //     (RH01), Central (RH02), the hubs and RDCs. On dev that is 25
                //     of 462.
                //   * the sheet holds 152 codes that are not in tblLocation here.
                // A plain join either way silently hides stores, which is exactly
                // what "RH01 is missing" was. So: full outer join, MW where it is
                // known and HasMinWage = 0 where it is not, and the page decides
                // what to do about a store with no wage on file.
                var sql = @"
IF OBJECT_ID('dbo.tblStoreMinimumWage') IS NULL
BEGIN
    SELECT  StCode     = l.STCode,
            StoreName  = l.LocationName,
            StateName  = CAST('' AS nvarchar(100)),
            [Status]   = CAST('' AS varchar(20)),
            MinWage    = CAST(0 AS decimal(18,2)),
            HasMinWage = CAST(0 AS bit)
    FROM dbo.tblLocation l WITH (NOLOCK)
    WHERE ISNULL(l.STCode, '') <> ''
    ORDER BY l.LocationName, l.STCode;
END
ELSE
BEGIN
    SELECT  StCode     = COALESCE(s.StCode, l.STCode),
            StoreName  = COALESCE(NULLIF(s.StoreName, ''), l.LocationName, ''),
            StateName  = ISNULL(s.StateName, ''),
            [Status]   = ISNULL(s.[Status], ''),
            MinWage    = ISNULL(s.MinWage, 0),
            HasMinWage = CAST(CASE WHEN s.StCode IS NULL THEN 0 ELSE 1 END AS bit)
    FROM dbo.tblStoreMinimumWage s WITH (NOLOCK)
    FULL OUTER JOIN dbo.tblLocation l WITH (NOLOCK)
         ON l.STCode = s.StCode AND ISNULL(l.STCode, '') <> ''
    WHERE COALESCE(s.StCode, l.STCode) IS NOT NULL
      AND COALESCE(s.StCode, l.STCode) <> ''
      -- CLOSED hides only sheet stores that are closed; a location with no
      -- sheet row has no status and must never be filtered out by it.
      AND (@IncludeClosed = 1 OR ISNULL(s.[Status], '') <> 'CLOSED')
    ORDER BY StoreName, StCode;
END";

                var rows = new List<object>();

                await using var conn = new SqlConnection(_context.Database.GetConnectionString());
                await conn.OpenAsync(cancellationToken);
                await using var cmd = new SqlCommand(sql, conn) { CommandTimeout = 60 };
                cmd.Parameters.Add(new SqlParameter("@IncludeClosed", SqlDbType.Bit) { Value = includeClosed });

                await using var reader = await cmd.ExecuteReaderAsync(cancellationToken);
                while (await reader.ReadAsync(cancellationToken))
                {
                    rows.Add(new
                    {
                        stCode = reader["StCode"] as string ?? string.Empty,
                        storeName = reader["StoreName"] as string ?? string.Empty,
                        stateName = reader["StateName"] as string ?? string.Empty,
                        status = reader["Status"] as string ?? string.Empty,
                        minWage = reader["MinWage"] == DBNull.Value ? 0m : Convert.ToDecimal(reader["MinWage"]),
                        hasMinWage = reader["HasMinWage"] != DBNull.Value && Convert.ToBoolean(reader["HasMinWage"]),
                    });
                }

                return Ok(new { status = true, message = "Store minimum wages fetched.", data = rows });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Failed to fetch store minimum wages.");
                return StatusCode(500, new { status = false, message = "Failed to fetch store minimum wages.", error = ex.Message });
            }
        }
    }
}

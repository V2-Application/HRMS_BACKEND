using Microsoft.Data.SqlClient;
using System.Data;
using System.Security.Claims;

namespace HRMSAPI.Extension
{
    /// <summary>
    /// Server-side "who may see which employees" (19-Oct-2026). Until now the Employees Master page
    /// downloaded every employee and filtered in the browser, and the APIs only required a login --
    /// any logged-in user could read anyone's record. These helpers apply the SAME rules the
    /// browser applied (EmployeesList.jsx fetchData), but on the server:
    ///   1. page permission: the caller's login role must have the given RBAC SubModule ticked
    ///      (checked directly on RBACNode -- unlike PageAccessService it does not fail open for
    ///      routes missing from tblPageRouteMap). Master / SuperAdmin / IT Superadmin always pass.
    ///   2. scope: store-visibility mapping (GetPermissionIndexForECode: allowed stores minus
    ///      dept / designation exceptions) -> else login locations (usp_GetLocationByRole) ->
    ///      else StoreHR = own store -> else store-scoped roles (CM, RM, ZM, ...) = nothing ->
    ///      else every employee.
    /// </summary>
    public static class EmployeeDataAccess
    {
        public const string EmployeesMasterPage = "Employees Master";
        public const string CandidateListPage = "Candidate List";

        private static readonly HashSet<string> AdminRoles = new(StringComparer.OrdinalIgnoreCase) { "master", "superadmin", "itsuperadmin" };

        // Same list as STORE_SCOPED_ROLES in EmployeesList.jsx (space-insensitive, case-insensitive).
        private static readonly HashSet<string> StoreScopedRoles = new(StringComparer.OrdinalIgnoreCase)
        { "clustermanager", "regionalmanager", "zone", "retailhead", "retailcm/rm", "retailzm", "retailhierarchy" };

        public static string NormRole(string? r) => (r ?? string.Empty).Replace(" ", string.Empty).ToLowerInvariant();
        public static bool IsAdmin(string? role) => AdminRoles.Contains(NormRole(role));
        private static string N(object? v) => v == null || v is DBNull ? string.Empty : v.ToString()!.Trim().ToLowerInvariant();

        public static (long employeeId, string role) Caller(ClaimsPrincipal user)
        {
            long.TryParse(user.FindFirst("EmployeeId")?.Value, out var id);
            return (id, user.FindFirst("Role")?.Value ?? string.Empty);
        }

        /// <summary>True when the caller's login role has any of the SubModules ticked, or is an admin role.</summary>
        public static async Task<bool> HasPageAsync(string connectionString, string role, params string[] subModuleNames)
        {
            if (IsAdmin(role)) return true;
            if (string.IsNullOrWhiteSpace(role) || subModuleNames.Length == 0) return false;
            await using var conn = new SqlConnection(connectionString);
            await conn.OpenAsync();
            await using var cmd = conn.CreateCommand();
            var names = string.Join(",", subModuleNames.Select((_, i) => "@S" + i));
            cmd.CommandText = $@"
SELECT COUNT(*) FROM dbo.tblRole r
JOIN dbo.RBACNode n ON n.RoleId = r.RoleId AND n.NodeType = 'SubModule' AND n.IsChecked = 1
JOIN dbo.SubModuleMaster sm ON sm.Id = n.RefId AND ISNULL(sm.IsDeleted, 0) = 0
WHERE r.RoleName = @Role AND sm.SubModuleName IN ({names})";
            cmd.Parameters.AddWithValue("@Role", role);
            for (int i = 0; i < subModuleNames.Length; i++) cmd.Parameters.AddWithValue("@S" + i, subModuleNames[i]);
            return Convert.ToInt32(await cmd.ExecuteScalarAsync()) > 0;
        }

        public sealed class Scope
        {
            public bool All { get; init; }
            public HashSet<string> Stores { get; } = new();
            public HashSet<string> DeptExceptions { get; } = new();    // "st|dept"
            public HashSet<string> DesigExceptions { get; } = new();   // "st|dept|desg"
            public string Reason { get; init; } = string.Empty;

            public bool Allows(object? stCode, object? deptId, object? desigId)
            {
                if (All) return true;
                string st = N(stCode), d = N(deptId), g = N(desigId);
                if (!Stores.Contains(st)) return false;
                if (DeptExceptions.Contains($"{st}|{d}")) return false;
                if (DesigExceptions.Contains($"{st}|{d}|{g}")) return false;
                return true;
            }
        }

        /// <summary>The caller's employee scope -- mirrors EmployeesList.jsx fetchData step by step.</summary>
        public static async Task<Scope> ResolveScopeAsync(string connectionString, long employeeId, string role)
        {
            await using var conn = new SqlConnection(connectionString);
            await conn.OpenAsync();

            string ecode = string.Empty, ownStore = string.Empty;
            await using (var c = conn.CreateCommand())
            {
                c.CommandText = @"SELECT TOP 1 e.Ecode, l.STCode FROM dbo.tblEmployee e LEFT JOIN dbo.tblLocation l ON l.LocationId = e.LocationId WHERE e.EmployeeId = @E";
                c.Parameters.AddWithValue("@E", employeeId);
                await using var r = await c.ExecuteReaderAsync();
                if (await r.ReadAsync()) { ecode = r[0] as string ?? string.Empty; ownStore = N(r[1]); }
            }
            if (ecode.Length == 0) return new Scope { All = false, Reason = "caller not found" };

            // 1) store-visibility mapping (allowed stores minus exceptions)
            var scope = new Scope { All = false, Reason = "store visibility mapping" };
            await using (var c = conn.CreateCommand())
            {
                c.CommandText = "EXEC dbo.GetPermissionIndexForECode @ECode, @StCode, @DeptId";
                c.Parameters.AddWithValue("@ECode", ecode);
                c.Parameters.AddWithValue("@StCode", DBNull.Value);
                c.Parameters.AddWithValue("@DeptId", DBNull.Value);
                try
                {
                    await using var r = await c.ExecuteReaderAsync();
                    while (await r.ReadAsync()) scope.Stores.Add(N(r["StCode"]));
                    if (await r.NextResultAsync()) while (await r.ReadAsync()) scope.DeptExceptions.Add($"{N(r["StCode"])}|{N(r["DeptId"])}");
                    if (await r.NextResultAsync()) while (await r.ReadAsync()) scope.DesigExceptions.Add($"{N(r["StCode"])}|{N(r["DeptId"])}|{N(r["DesigId"])}");
                }
                catch (SqlException) { /* no mapping proc / no rows -> fall through like the browser did */ }
            }
            if (scope.Stores.Count > 0 || scope.DeptExceptions.Count > 0 || scope.DesigExceptions.Count > 0) return scope;

            // 2) login locations
            var loc = new Scope { All = false, Reason = "login locations" };
            await using (var c = conn.CreateCommand())
            {
                c.CommandText = "EXEC dbo.usp_GetLocationByRole @Ecode";
                c.Parameters.AddWithValue("@Ecode", ecode);
                try
                {
                    await using var r = await c.ExecuteReaderAsync();
                    while (await r.ReadAsync()) { var st = N(r["STCode"]); if (st.Length > 0) loc.Stores.Add(st); }
                }
                catch (SqlException) { }
            }
            if (loc.Stores.Count > 0) return loc;

            // 3) StoreHR -> own store; 4) store-scoped roles -> nothing; 5) everyone else -> all
            string nr = NormRole(role);
            if (nr == "storehr") { var s = new Scope { All = false, Reason = "own store" }; if (ownStore.Length > 0) s.Stores.Add(ownStore); return s; }
            if (StoreScopedRoles.Contains(nr)) return new Scope { All = false, Reason = "store-scoped role without mapping" };
            return new Scope { All = true, Reason = "all employees" };
        }

        /// <summary>Store / department / designation of one employee (for single-record checks).</summary>
        public static async Task<(string stCode, string deptId, string desigId, bool found)> TargetOrgAsync(string connectionString, long targetEmployeeId)
        {
            await using var conn = new SqlConnection(connectionString);
            await conn.OpenAsync();
            await using var c = conn.CreateCommand();
            c.CommandText = @"SELECT TOP 1 l.STCode, e.DepartmentId, e.DesignationId FROM dbo.tblEmployee e LEFT JOIN dbo.tblLocation l ON l.LocationId = e.LocationId WHERE e.EmployeeId = @E";
            c.Parameters.AddWithValue("@E", targetEmployeeId);
            await using var r = await c.ExecuteReaderAsync();
            if (!await r.ReadAsync()) return (string.Empty, string.Empty, string.Empty, false);
            return (r[0]?.ToString() ?? string.Empty, r[1]?.ToString() ?? string.Empty, r[2]?.ToString() ?? string.Empty, true);
        }

        /// <summary>
        /// May the caller read this one employee's full record? Self always; otherwise the Employees
        /// Master page AND the employee inside the caller's scope.
        /// </summary>
        public static async Task<bool> CanReadEmployeeAsync(string connectionString, ClaimsPrincipal user, long targetEmployeeId)
        {
            var (callerId, role) = Caller(user);
            if (callerId > 0 && callerId == targetEmployeeId) return true;
            if (!await HasPageAsync(connectionString, role, EmployeesMasterPage)) return false;
            if (IsAdmin(role)) return true;
            var scope = await ResolveScopeAsync(connectionString, callerId, role);
            if (scope.All) return true;
            var t = await TargetOrgAsync(connectionString, targetEmployeeId);
            return t.found && scope.Allows(t.stCode, t.deptId, t.desigId);
        }
    }
}

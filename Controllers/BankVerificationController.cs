using HRMSAPI.Data;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Collections.Concurrent;
using System.Security.Claims;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace HRMSAPI.Controllers
{
    /// <summary>
    /// Bank account check through Sandbox.co.in (KYC / Bank APIs). Every call is made only when the
    /// user presses a button on the Bank Verification page -- nothing runs automatically.
    ///
    /// Keys live in config section "SandboxBankVerification:{Test|Live}" (BaseUrl, ApiKey, ApiSecret),
    /// kept in appsettings.Development.json (git-ignored, removed from every publish). When the section
    /// is missing the endpoints answer 503, so builds without keys are harmless.
    ///   Test = https://test-api.sandbox.co.in, mock responses only, free.
    ///   Live = https://api.sandbox.co.in, real bank check, billed per call.
    /// Read-only towards HRMS: the employee lookup only reads tblEmployee; nothing is written.
    /// </summary>
    [Route("api/[controller]")]
    [ApiController]
    [Authorize]
    public class BankVerificationController : ControllerBase
    {
        private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(60) };
        // access token per environment, valid 24h on Sandbox's side; refreshed after 23h
        private static readonly ConcurrentDictionary<string, (string Token, DateTime Expires)> Tokens = new();
        private static readonly Regex IfscRx = new(@"^[A-Za-z]{4}[A-Za-z0-9]{7}$");
        private static readonly Regex MobileRx = new(@"^[6-9]\d{9}$");
        private static readonly string[] AllowedRoles = { "it superadmin" };

        private readonly HRMSContext _context;
        private readonly IConfiguration _config;
        private readonly ILogger<BankVerificationController> _logger;

        public BankVerificationController(HRMSContext context, IConfiguration config, ILogger<BankVerificationController> logger)
        {
            _context = context;
            _config = config;
            _logger = logger;
        }

        public class VerifyRequest
        {
            public string? Ifsc { get; set; }
            public string? AccountNumber { get; set; }
            public string? Name { get; set; }
            public string? Mobile { get; set; }
            /// <summary>"pennyless" (default, no money moves) or "pennydrop" (deposits Rs 1, returns UTR).</summary>
            public string? Method { get; set; }
            /// <summary>"test" (default) or "live".</summary>
            public string? Environment { get; set; }
        }

        private bool CallerAllowed()
        {
            var role = (User.FindFirst("Role")?.Value ?? User.FindFirst(ClaimTypes.Role)?.Value ?? "").Trim().ToLowerInvariant();
            return AllowedRoles.Contains(role);
        }

        private string CallerId() => User.FindFirst("EmployeeId")?.Value ?? "?";

        private static string Mask(string? acc) =>
            string.IsNullOrEmpty(acc) ? "" : acc.Length <= 4 ? new string('*', acc.Length) : new string('*', acc.Length - 4) + acc[^4..];

        private (string BaseUrl, string Key, string Secret)? Env(string env)
        {
            var s = _config.GetSection($"SandboxBankVerification:{(env == "live" ? "Live" : "Test")}");
            string? b = s["BaseUrl"], k = s["ApiKey"], x = s["ApiSecret"];
            if (string.IsNullOrWhiteSpace(b) || string.IsNullOrWhiteSpace(k) || string.IsNullOrWhiteSpace(x)) return null;
            return (b.TrimEnd('/'), k, x);
        }

        private async Task<string> GetTokenAsync(string env, (string BaseUrl, string Key, string Secret) c, CancellationToken ct)
        {
            if (Tokens.TryGetValue(env, out var t) && t.Expires > DateTime.UtcNow) return t.Token;
            using var req = new HttpRequestMessage(HttpMethod.Post, $"{c.BaseUrl}/authenticate");
            req.Headers.Add("x-api-key", c.Key);
            req.Headers.Add("x-api-secret", c.Secret);
            req.Headers.Add("x-api-version", "1.0.0");
            using var res = await Http.SendAsync(req, ct);
            var body = await res.Content.ReadAsStringAsync(ct);
            if (!res.IsSuccessStatusCode)
                throw new InvalidOperationException($"Sandbox login failed (HTTP {(int)res.StatusCode}): {Short(body)}");
            using var doc = JsonDocument.Parse(body);
            string? token = doc.RootElement.TryGetProperty("data", out var d) && d.TryGetProperty("access_token", out var a) ? a.GetString()
                          : doc.RootElement.TryGetProperty("access_token", out var a2) ? a2.GetString() : null;
            if (string.IsNullOrEmpty(token)) throw new InvalidOperationException("Sandbox login returned no access token.");
            Tokens[env] = (token, DateTime.UtcNow.AddHours(23));
            return token;
        }

        private static string Short(string s) => s.Length > 400 ? s[..400] + "..." : s;

        /// <summary>GET with the cached token; on 401/403 logs in again once and retries.</summary>
        private async Task<(int Status, string Body)> SandboxGetAsync(string env, (string BaseUrl, string Key, string Secret) c, string pathAndQuery, CancellationToken ct)
        {
            for (int attempt = 0; attempt < 2; attempt++)
            {
                var token = await GetTokenAsync(env, c, ct);
                using var req = new HttpRequestMessage(HttpMethod.Get, c.BaseUrl + pathAndQuery);
                req.Headers.TryAddWithoutValidation("Authorization", token); // raw token, no "Bearer"
                req.Headers.Add("x-api-key", c.Key);
                req.Headers.Add("x-api-version", "1.0.0");
                using var res = await Http.SendAsync(req, ct);
                var body = await res.Content.ReadAsStringAsync(ct);
                if ((res.StatusCode == System.Net.HttpStatusCode.Unauthorized || res.StatusCode == System.Net.HttpStatusCode.Forbidden) && attempt == 0)
                {
                    Tokens.TryRemove(env, out _);
                    continue;
                }
                return ((int)res.StatusCode, body);
            }
            return (500, "");
        }

        private static object? ParseJson(string body)
        {
            try { return JsonSerializer.Deserialize<JsonElement>(body); } catch { return body; }
        }

        /// <summary>Which environments have keys configured (for the page's selector).</summary>
        [HttpGet("config")]
        public IActionResult GetConfig() => Ok(new
        {
            Status = true,
            Test = Env("test") != null,
            Live = Env("live") != null,
            Allowed = CallerAllowed(),
        });

        /// <summary>Bank details saved on the employee master, to pre-fill the form. Read-only.</summary>
        [HttpGet("employee/{ecode}")]
        public async Task<IActionResult> GetEmployeeBank(string ecode, CancellationToken ct)
        {
            if (!CallerAllowed()) return StatusCode(403, new { Status = false, Message = "Only the IT Superadmin role can use bank verification." });
            ecode = (ecode ?? "").Trim();
            var e = await _context.tblEmployees.AsNoTracking()
                .Where(x => x.Ecode == ecode)
                .Select(x => new { x.EmployeeId, x.Ecode, Name = x.FULL_NAME, x.IsActive, AccountNumber = x.A_C_NO, Ifsc = x.BANK_IFSC_CODE, BankName = x.BANK_NAME, Mobile = x.MOBILE })
                .FirstOrDefaultAsync(ct);
            if (e == null) return NotFound(new { Status = false, Message = $"Employee {ecode} not found." });
            return Ok(new { Status = true, Data = e });
        }

        /// <summary>IFSC lookup (bank / branch / NEFT-IMPS-RTGS-UPI support).</summary>
        [HttpGet("ifsc/{ifsc}")]
        public async Task<IActionResult> LookupIfsc(string ifsc, [FromQuery] string? environment, CancellationToken ct)
        {
            if (!CallerAllowed()) return StatusCode(403, new { Status = false, Message = "Only the IT Superadmin role can use bank verification." });
            ifsc = (ifsc ?? "").Trim().ToUpperInvariant();
            if (!IfscRx.IsMatch(ifsc)) return BadRequest(new { Status = false, Message = "IFSC must be 11 characters: 4 letters + 7 letters/digits (e.g. HDFC0001234)." });
            var env = string.Equals(environment, "live", StringComparison.OrdinalIgnoreCase) ? "live" : "test";
            var c = Env(env);
            if (c == null) return StatusCode(503, new { Status = false, Message = $"Bank verification ({env}) keys are not configured on this server." });
            try
            {
                var (status, body) = await SandboxGetAsync(env, c.Value, $"/bank/{Uri.EscapeDataString(ifsc)}", ct);
                _logger.LogInformation("BankVerification IFSC {Ifsc} env={Env} by {Caller} -> {Status}", ifsc, env, CallerId(), status);
                return Ok(new { Status = status == 200, HttpStatus = status, Environment = env, Message = status == 404 ? "IFSC not found." : status == 200 ? "IFSC found." : $"Sandbox returned HTTP {status}.", Data = ParseJson(body) });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "BankVerification IFSC {Ifsc} env={Env} failed", ifsc, env);
                return StatusCode(502, new { Status = false, Message = ex.Message });
            }
        }

        /// <summary>Verify account number + IFSC (penny-less by default, or penny-drop).</summary>
        [HttpPost("verify")]
        public async Task<IActionResult> Verify([FromBody] VerifyRequest r, CancellationToken ct)
        {
            if (!CallerAllowed()) return StatusCode(403, new { Status = false, Message = "Only the IT Superadmin role can use bank verification." });
            var ifsc = (r?.Ifsc ?? "").Trim().ToUpperInvariant();
            var acc = Regex.Replace(r?.AccountNumber ?? "", @"\s+", "");
            var name = (r?.Name ?? "").Trim();
            var mobile = (r?.Mobile ?? "").Trim();
            if (!IfscRx.IsMatch(ifsc)) return BadRequest(new { Status = false, Message = "IFSC must be 11 characters: 4 letters + 7 letters/digits (e.g. HDFC0001234)." });
            if (acc.Length == 0 || acc.Length > 40 || !Regex.IsMatch(acc, @"^[A-Za-z0-9]+$")) return BadRequest(new { Status = false, Message = "Account number is required (letters/digits only, max 40)." });
            if (name.Length > 100) return BadRequest(new { Status = false, Message = "Name can be at most 100 characters." });
            if (mobile.Length > 0 && !MobileRx.IsMatch(mobile)) return BadRequest(new { Status = false, Message = "Mobile must be a 10-digit Indian number starting with 6-9." });

            var env = string.Equals(r?.Environment, "live", StringComparison.OrdinalIgnoreCase) ? "live" : "test";
            var pennyDrop = string.Equals(r?.Method, "pennydrop", StringComparison.OrdinalIgnoreCase);
            var c = Env(env);
            if (c == null) return StatusCode(503, new { Status = false, Message = $"Bank verification ({env}) keys are not configured on this server." });

            var path = $"/bank/{Uri.EscapeDataString(ifsc)}/accounts/{Uri.EscapeDataString(acc)}/{(pennyDrop ? "verify" : "penniless-verify")}";
            var q = new List<string>();
            if (name.Length > 0) q.Add("name=" + Uri.EscapeDataString(name));
            if (mobile.Length > 0) q.Add("mobile=" + Uri.EscapeDataString(mobile));
            if (q.Count > 0) path += "?" + string.Join("&", q);

            try
            {
                var (status, body) = await SandboxGetAsync(env, c.Value, path, ct);
                _logger.LogInformation("BankVerification {Method} env={Env} ifsc={Ifsc} acc={Acc} by {Caller} -> HTTP {Status}",
                    pennyDrop ? "penny-drop" : "penny-less", env, ifsc, Mask(acc), CallerId(), status);

                bool? exists = null; string? nameAtBank = null, msg = null, utr = null, amount = null;
                try
                {
                    using var doc = JsonDocument.Parse(body);
                    var root = doc.RootElement;
                    var d = root.TryGetProperty("data", out var dd) && dd.ValueKind == JsonValueKind.Object ? dd : root;
                    if (d.TryGetProperty("account_exists", out var ae) && (ae.ValueKind == JsonValueKind.True || ae.ValueKind == JsonValueKind.False)) exists = ae.GetBoolean();
                    if (d.TryGetProperty("name_at_bank", out var nb)) nameAtBank = nb.ToString();
                    if (d.TryGetProperty("utr", out var u)) utr = u.ToString();
                    if (d.TryGetProperty("amount_deposited", out var am)) amount = am.ToString();
                    if (d.TryGetProperty("message", out var m)) msg = m.ToString();
                    else if (root.TryGetProperty("message", out var m2)) msg = m2.ToString();
                }
                catch { /* non-JSON answer: returned raw below */ }
                if (env == "test" && status == 404 && body.Contains("mockRequestNotFoundError"))
                    msg = "Test mode only answers Sandbox's own sample requests (mock data). Use Live to check a real account.";

                return Ok(new
                {
                    Status = status == 200,
                    HttpStatus = status,
                    Environment = env,
                    Method = pennyDrop ? "pennydrop" : "pennyless",
                    AccountExists = exists,
                    NameAtBank = nameAtBank,
                    Message = msg ?? (status == 200 ? "Checked." : $"Sandbox returned HTTP {status}."),
                    Utr = utr,
                    AmountDeposited = amount,
                    Raw = ParseJson(body),
                });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "BankVerification verify env={Env} ifsc={Ifsc} acc={Acc} failed", env, ifsc, Mask(acc));
                return StatusCode(502, new { Status = false, Message = ex.Message });
            }
        }
    }
}

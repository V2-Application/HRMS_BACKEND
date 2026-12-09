using System.Drawing;
using System.Net;
using System.Text;
using System.Text.Json;
using Emgu.CV;
using Emgu.CV.CvEnum;
using Emgu.CV.Util;

namespace HRMSAPI.Services.NocReview
{
    /// <summary>What HR expects to see on the NOC (from the sheet / employee master).</summary>
    public record NocExpected(string Ecode, string? Name, string? Department, string? Designation, string? StoreCode, string? Location, DateTime? DateOfLeaving);

    /// <summary>Result of one AI check. Status is derived in code from the individual checks.</summary>
    public class NocAiResult
    {
        public bool Legible { get; set; }
        public bool IsNocForm { get; set; }
        public string EcodeMatch { get; set; } = "not_found";
        public string NameMatch { get; set; } = "not_found";
        public string DepartmentMatch { get; set; } = "not_found";
        public string DesignationMatch { get; set; } = "not_found";
        public string DolMatch { get; set; } = "not_found";
        public bool StoreMgrSigned { get; set; }
        public bool AccountsSigned { get; set; }
        public bool LpSigned { get; set; }
        public bool LobmSigned { get; set; }
        public string NoDuesAllRows { get; set; } = "no";      // yes / partial / no
        public bool DuesPending { get; set; }
        public string SignaturesPresent { get; set; } = "no";  // yes = SM + LP signed
        public int SignatureCount { get; set; }
        public bool StoreStampPresent { get; set; }
        public bool LpStampPresent { get; set; }
        public int StampCount { get; set; }
        public bool StampPresent => StampCount > 0 || StoreStampPresent || LpStampPresent;
        public string HandoverFilled { get; set; } = "no";
        public string? ExtractedEcode { get; set; }
        public string? ExtractedName { get; set; }
        public string? ExtractedDepartment { get; set; }
        public string? ExtractedDesignation { get; set; }
        public string? ExtractedDoj { get; set; }
        public string? ExtractedResignationDate { get; set; }
        public string? ExtractedLastWorkingDate { get; set; }
        public string? ExtractedRelievingDate { get; set; }
        public string Remarks { get; set; } = "";
        public string Status { get; set; } = "";
        public string Model { get; set; } = "";
        public int InputTokens { get; set; }
        public int OutputTokens { get; set; }
    }

    /// <summary>
    /// Checks one NOC attachment with Google Gemini (vision + JSON schema output).
    /// Config: "NocReview:GeminiApiKey" (or env GEMINI_API_KEY) and optional "NocReview:GeminiModel".
    /// Keep the key in appsettings.Development.json locally / the server's own config - never in git.
    /// No key = IsConfigured false and the API answers 503; nothing else breaks.
    /// </summary>
    public class NocReviewAi
    {
        public const string DefaultModel = "gemini-2.5-pro";
        private const long MaxDownloadBytes = 25 * 1024 * 1024;
        private const int MaxImageSide = 2000;
        private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(60) };
        private static readonly HttpClient GeminiHttp = new() { Timeout = TimeSpan.FromSeconds(180) };

        private readonly IConfiguration _config;
        private readonly IWebHostEnvironment _env;
        private readonly string? _key;

        public NocReviewAi(IConfiguration config, IWebHostEnvironment env)
        {
            _config = config;
            _env = env;
            var key = config["NocReview:GeminiApiKey"];
            if (string.IsNullOrWhiteSpace(key)) key = Environment.GetEnvironmentVariable("GEMINI_API_KEY");
            _key = string.IsNullOrWhiteSpace(key) ? null : key.Trim();
        }

        public bool IsConfigured => _key != null;
        public string ModelId => string.IsNullOrWhiteSpace(_config["NocReview:GeminiModel"]) ? DefaultModel : _config["NocReview:GeminiModel"]!.Trim();

        // ----------------------------------------------------------------- attachment loading

        /// <summary>Hosts whose links may be downloaded (the portal's own upload server by default).</summary>
        private HashSet<string> AllowedHosts()
        {
            var list = _config.GetSection("NocReview:AllowedHosts").Get<string[]>() ?? new[] { "v2parivar.v2retail.com" };
            return new HashSet<string>(list.Select(h => h.Trim().ToLowerInvariant()));
        }

        /// <summary>
        /// Loads the file behind an attachment link. Links to this portal's /Uploads/... are read straight from
        /// wwwroot when the file is on this server; otherwise downloaded, but only from an allowed host.
        /// </summary>
        public async Task<(byte[] Bytes, string Kind, string MediaType)> LoadAttachmentAsync(string url, CancellationToken ct)
        {
            if (string.IsNullOrWhiteSpace(url)) throw new NocReviewException("No attachment link in the sheet.");
            var clean = url.Trim().Replace('\\', '/');
            if (!Uri.TryCreate(clean, UriKind.Absolute, out var uri) || (uri.Scheme != "https" && uri.Scheme != "http"))
                throw new NocReviewException("Attachment link is not a valid http(s) URL.");

            byte[]? bytes = null;
            var path = Uri.UnescapeDataString(uri.AbsolutePath);
            if (path.StartsWith("/Uploads/", StringComparison.OrdinalIgnoreCase))
            {
                var root = Path.GetFullPath(Path.Combine(_env.ContentRootPath, "wwwroot", "Uploads"));
                var full = Path.GetFullPath(Path.Combine(_env.ContentRootPath, "wwwroot", path.TrimStart('/')));
                if (full.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) && File.Exists(full))
                    bytes = await File.ReadAllBytesAsync(full, ct);
            }

            if (bytes == null)
            {
                if (!AllowedHosts().Contains(uri.Host.ToLowerInvariant()))
                    throw new NocReviewException($"Links from '{uri.Host}' are not allowed (allowed: {string.Join(", ", AllowedHosts())}).");
                using var res = await Http.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, ct);
                if (!res.IsSuccessStatusCode) throw new NocReviewException($"Attachment could not be downloaded (HTTP {(int)res.StatusCode}).");
                if (res.Content.Headers.ContentLength > MaxDownloadBytes) throw new NocReviewException("Attachment is larger than 25 MB.");
                bytes = await res.Content.ReadAsByteArrayAsync(ct);
                if (bytes.LongLength > MaxDownloadBytes) throw new NocReviewException("Attachment is larger than 25 MB.");
            }

            var (kind, media) = Sniff(bytes);
            if (kind == "unknown") throw new NocReviewException("Attachment is not an image (JPG/PNG/WEBP/GIF) or PDF.");
            return (bytes, kind, media);
        }

        private static (string Kind, string Media) Sniff(byte[] b)
        {
            if (b.Length > 4 && b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46) return ("pdf", "application/pdf");
            if (b.Length > 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return ("image", "image/jpeg");
            if (b.Length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return ("image", "image/png");
            if (b.Length > 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return ("image", "image/gif");
            if (b.Length > 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) return ("image", "image/webp");
            return ("unknown", "");
        }

        /// <summary>Phone photos are often 4000px / 6 MB+ (API limit 5 MB). Shrink to 2000px JPEG.</summary>
        private static (byte[] Bytes, string Media) ShrinkImage(byte[] bytes, string media)
        {
            try
            {
                using var src = new Mat();
                CvInvoke.Imdecode(bytes, (ImreadModes)1 /* colour */, src);
                if (src.IsEmpty) return (bytes, media);
                int w = src.Width, h = src.Height, side = Math.Max(w, h);
                if (side <= MaxImageSide && bytes.Length < 4_500_000) return (bytes, media);
                double f = Math.Min(1.0, (double)MaxImageSide / side);
                using var dst = new Mat();
                CvInvoke.Resize(src, dst, new Size(Math.Max(1, (int)(w * f)), Math.Max(1, (int)(h * f))), 0, 0, Inter.Area);
                using var buf = new VectorOfByte();
                CvInvoke.Imencode(".jpg", dst, buf, new KeyValuePair<ImwriteFlags, int>(ImwriteFlags.JpegQuality, 85));
                return (buf.ToArray(), "image/jpeg");
            }
            catch
            {
                return (bytes, media); // fall back to the original; the API will say if it is too big
            }
        }

        // ----------------------------------------------------------------- the check

        // Built from the reference form HR confirmed as correct (09-Dec-2026, V66418 LALIT KUMAR, Batala store).
        private const string SystemPrompt = """
You verify exit documents for V2 Retail's HR team. Each request has one attachment that should be the
employee's NOC: V2 Retail's "NO DUES / CLEARANCE FORM". The correct form looks like this:

  Header: "V2 RETAIL LTD" with the V2 logo, title "NO DUES / CLEARANCE FORM".
  Employee block: Name, Emp. Code (e.g. V66418), Department (e.g. RETAIL OPERATION), Designation
    (e.g. LOBM), Date of Joining, Resignation date, Last working date, Relieving Date.
  Sign-off table with columns SR. / DEPARTMENT(S) / DESCRIPTIONS / OUTSTANDING DUES / SIGN. / REMARKS and rows:
    1 STORE MGR./BRANCH MGR.   2 ACCOUNTS (HEAD CASHIER)   3 LP / AREA LP   4 LOBM
    Each row normally says "NO DUES" under outstanding dues (and/or remarks).
    The Store Manager and the LP / Area LP sign their rows; Accounts and LOBM rows are often not signed.
  Handover: "I HAVE HANDED OVER THE CHARGE TO MY DEPTT. HEAD MR/MRS" with NAME and E.CODE (the leaving
    employee), then "I HAVE TAKEN OVER THE CHARGE FROM THE EMPLOYEE" with NAME, ECODE, DESIG of the person
    taking over (usually the store manager).
  Stamps: usually two round rubber stamps at the bottom - the store's stamp (e.g. "V2 RETAIL <TOWN> SM",
    signed by the store manager) and the LP stamp (e.g. "V2 RETAIL <TOWN> INTERNAL", signed by the LP).
    Stamps may also be placed over the SIGN. column.

Older / store-printed versions of the same form are common and are equally valid. Their sign-off rows may be
named or ordered differently, e.g. "ACCOUNTS/HEAD CASHIER", "OPERATIONS MANAGER", "L.P.T./ADMIN",
"INT / AREA LP", "LP / AREA LP". Map them: any LP / LPT / INT / loss-prevention row = the LP row; store manager /
branch manager row = Store Mgr row; Accounts / head cashier = Accounts; LOBM row = LOBM (may be absent).
The page may be photographed sideways or upside down - read it in any orientation.

Compare the attachment with the expected details in the request and report only what you see:

- legible: false only if the page is too blurred, dark, cropped or small to read the key fields.
- is_noc_form: true for this no-dues / clearance form (also an older or slightly different V2 no-dues
  layout); false for anything else (resignation letter, ID card, payslip, blank page, selfie, other photo).
- ecode_match / name_match / department_match / designation_match:
    "match"     - written on the form and agrees with the expected value. Treat spelling variants, spaces,
                  initials, case and common abbreviations as a match ("RETAIL OPERATION" = "RETAIL OPERATIONS",
                  "SM" = "STORE MANAGER", "Lalit Kr" = "LALIT KUMAR"). Handwritten digits: read carefully.
    "mismatch"  - a value is written but clearly belongs to a different person / department / designation.
  Department: stores often write the employee's floor section or sub-department instead (e.g. "MENS (MS-L)",
  "LADIES", "KIDS", "FOOTWEAR", "CASH", "STORE OPS"). For an employee whose expected department is Retail
  Operations (or a store department) such a section is a "match". Use "mismatch" only for a clearly different
  function (e.g. form says ACCOUNTS or IT while the expected department is RETAIL OPERATIONS).
  Designation: a trainee/level prefix does not change the role ("NAPS LOBM" = "LOBM", "SR. SM" = "SM"), but a
  different role is a mismatch ("SM" vs "ASM", "LOBM" vs "CASHIER").
    "not_found" - the field is blank or missing.
  If no expected value is given for a field, answer "match" when the form shows a value, else "not_found".
- dol_match: compare the expected date of leaving with the Relieving Date, or the Last working date when
  the relieving date is blank. "match" if equal (allow a difference of one day), "mismatch" if clearly
  different, "not_found" if neither date is written or no expected date is given.
- store_mgr_signed / accounts_signed / lp_signed / lobm_signed: true if that row's SIGN. column has a real
  signature (a scribble/initials). "NA", "OK", a tick, a dash or the words "No Dues" are not signatures.
  A signature that is clearly the leaving employee's own (same as on the handover line) does not count for a
  department row. If the form has no LOBM row, lobm_signed = false (it is not required).
- no_dues_all_rows: look at the OUTSTANDING DUES and REMARKS columns together for every sign-off row on the form.
  A row is cleared if either column says "No Dues", "Nil", "NA", "OK", "Good", "Clear", a dash, or a tick, or if
  the dues column is empty but the row is signed and its remark is positive. "yes" if every row is cleared,
  "partial" if some rows are neither cleared nor signed, "no" if no row is cleared.
- dues_pending: true only if some row shows an outstanding amount or a pending item (e.g. "Rs 500 due",
  "shortage", "keys not returned").
- signature_count: number of distinct signatures you can see anywhere on the page (including on stamps).
- store_stamp_present / lp_stamp_present: true if that stamp impression is visible (store "SM" stamp /
  LP "INTERNAL" stamp). If a stamp is visible but you cannot tell which, count it as the store stamp.
- stamp_count: number of stamp impressions visible.
- handover_filled: "yes" if the handover lines have the leaving employee's name/ecode and the taking-over
  person's name and ecode; "no" if blank or only partly filled.
- extracted_*: copy the values exactly as written (empty string if not present). Dates as written.
- remarks: one or two short sentences for HR naming what is wrong or missing, plain English, e.g.
  "Form belongs to RAMJEE KUMAR (V48591), not this employee." or "LP row not signed; no LP stamp."
  If everything is fine say "All details match; SM and LP signed, no dues, stamped."

Do not guess unreadable values: mark them not_found and say so in remarks.
""";

        // Gemini responseSchema (OpenAPI subset: upper-case types, no additionalProperties)
        private static object Schema()
        {
            object match = new { type = "STRING", @enum = new[] { "match", "mismatch", "not_found" } };
            object boolean = new { type = "BOOLEAN" };
            object str = new { type = "STRING" };
            var props = new Dictionary<string, object>
            {
                ["legible"] = boolean,
                ["is_noc_form"] = boolean,
                ["ecode_match"] = match,
                ["name_match"] = match,
                ["department_match"] = match,
                ["designation_match"] = match,
                ["dol_match"] = match,
                ["store_mgr_signed"] = boolean,
                ["accounts_signed"] = boolean,
                ["lp_signed"] = boolean,
                ["lobm_signed"] = boolean,
                ["no_dues_all_rows"] = new { type = "STRING", @enum = new[] { "yes", "partial", "no" } },
                ["dues_pending"] = boolean,
                ["signature_count"] = new { type = "INTEGER" },
                ["store_stamp_present"] = boolean,
                ["lp_stamp_present"] = boolean,
                ["stamp_count"] = new { type = "INTEGER" },
                ["handover_filled"] = new { type = "STRING", @enum = new[] { "yes", "no" } },
                ["extracted_ecode"] = str,
                ["extracted_name"] = str,
                ["extracted_department"] = str,
                ["extracted_designation"] = str,
                ["extracted_date_of_joining"] = str,
                ["extracted_resignation_date"] = str,
                ["extracted_last_working_date"] = str,
                ["extracted_relieving_date"] = str,
                ["remarks"] = str,
            };
            return new { type = "OBJECT", required = props.Keys.ToArray(), propertyOrdering = props.Keys.ToArray(), properties = props };
        }

        /// <summary>
        /// Valid = the NOC form of this employee with ecode, name, department and designation written and matching,
        /// "No Dues" in every row, Store Manager and LP signatures and at least one stamp (as on the reference form).
        /// Date of leaving and handover are reported (columns + remarks) but do not change the status.
        /// </summary>
        public static string DeriveStatus(NocAiResult r)
        {
            if (!r.Legible) return "Unreadable";
            if (!r.IsNocForm) return "Wrong Document";
            var fields = new[] { r.EcodeMatch, r.NameMatch, r.DepartmentMatch, r.DesignationMatch };
            if (fields.Contains("mismatch")) return "Mismatch";
            if (r.DuesPending) return "Dues Pending";
            if (fields.Contains("not_found") || !r.StoreMgrSigned || !r.LpSigned || r.NoDuesAllRows != "yes" || !r.StampPresent) return "Incomplete";
            return "Valid";
        }

        public async Task<NocAiResult> ReviewAsync(NocExpected exp, string attachmentUrl, CancellationToken ct)
        {
            if (_key == null) throw new NocReviewException("AI review is not configured on this server (no Gemini API key).");

            var (bytes, kind, media) = await LoadAttachmentAsync(attachmentUrl, ct);
            if (kind != "pdf") (bytes, media) = ShrinkImage(bytes, media);

            string V(string? s) => string.IsNullOrWhiteSpace(s) ? "(not given)" : s.Trim();
            var text = $"""
Expected details for this employee:
- Emp. Code: {V(exp.Ecode)}
- Name: {V(exp.Name)}
- Department: {V(exp.Department)}
- Designation: {V(exp.Designation)}
- Store code / location: {V(exp.StoreCode)}{(string.IsNullOrWhiteSpace(exp.Location) ? "" : " / " + exp.Location)}
- Date of leaving: {(exp.DateOfLeaving is DateTime d ? d.ToString("dd-MMM-yyyy") : "(not given)")}

Check the attached document against these details.
""";

            var model = ModelId;
            var body = new
            {
                systemInstruction = new { parts = new[] { new { text = SystemPrompt } } },
                contents = new[]
                {
                    new
                    {
                        role = "user",
                        parts = new object[]
                        {
                            new { inline_data = new { mime_type = media, data = Convert.ToBase64String(bytes) } },
                            new { text },
                        },
                    },
                },
                generationConfig = new { temperature = 0, responseMimeType = "application/json", responseSchema = Schema() },
            };

            string respText;
            using (var req = new HttpRequestMessage(HttpMethod.Post,
                       $"https://generativelanguage.googleapis.com/v1beta/models/{Uri.EscapeDataString(model)}:generateContent"))
            {
                req.Headers.Add("x-goog-api-key", _key);
                req.Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");
                HttpResponseMessage res;
                try { res = await GeminiHttp.SendAsync(req, ct); }
                catch (TaskCanceledException) when (!ct.IsCancellationRequested)
                {
                    throw new NocReviewException("Gemini did not answer in time - retrying.", retryable: true);
                }
                catch (HttpRequestException ex)
                {
                    throw new NocReviewException("Could not reach Gemini: " + ex.Message, retryable: true);
                }
                using (res)
                {
                    respText = await res.Content.ReadAsStringAsync(ct);
                    if (res.StatusCode == HttpStatusCode.TooManyRequests || (int)res.StatusCode >= 500)
                        throw new NocReviewException($"Gemini busy (HTTP {(int)res.StatusCode}) - retrying.", retryable: true);
                    if (!res.IsSuccessStatusCode)
                    {
                        string msg = respText;
                        try { msg = JsonDocument.Parse(respText).RootElement.GetProperty("error").GetProperty("message").GetString() ?? respText; } catch { }
                        throw new NocReviewException($"Gemini error (HTTP {(int)res.StatusCode}): {(msg.Length > 300 ? msg[..300] : msg)}");
                    }
                }
            }

            using var envelope = JsonDocument.Parse(respText);
            var root = envelope.RootElement;
            if (root.TryGetProperty("promptFeedback", out var pf) && pf.TryGetProperty("blockReason", out var br))
                throw new NocReviewException($"Gemini declined to check this document ({br.GetString()}) - please review it manually.");
            if (!root.TryGetProperty("candidates", out var cands) || cands.GetArrayLength() == 0)
                throw new NocReviewException("Gemini returned no answer - retry this row.");
            var cand = cands[0];
            var finish = cand.TryGetProperty("finishReason", out var fr) ? fr.GetString() : null;
            var json = cand.TryGetProperty("content", out var content) && content.TryGetProperty("parts", out var parts)
                ? string.Concat(parts.EnumerateArray().Where(p => p.TryGetProperty("text", out _) && !(p.TryGetProperty("thought", out var th) && th.ValueKind == JsonValueKind.True)).Select(p => p.GetProperty("text").GetString()))
                : "";
            if (string.IsNullOrWhiteSpace(json))
                throw new NocReviewException(finish is "SAFETY" or "RECITATION" or "PROHIBITED_CONTENT"
                    ? $"Gemini declined to check this document ({finish}) - please review it manually."
                    : $"Gemini returned an empty answer ({finish ?? "unknown"}) - retry this row.");
            if (finish == "MAX_TOKENS") throw new NocReviewException("The AI answer was cut off - retry this row.");
            int inTok = 0, outTok = 0;
            if (root.TryGetProperty("usageMetadata", out var um))
            {
                if (um.TryGetProperty("promptTokenCount", out var pt)) inTok = pt.GetInt32();
                if (um.TryGetProperty("candidatesTokenCount", out var ctk)) outTok = ctk.GetInt32();
                if (um.TryGetProperty("thoughtsTokenCount", out var tt)) outTok += tt.GetInt32();
            }

            using var doc = JsonDocument.Parse(json);
            var o = doc.RootElement;
            string S(string k) => o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
            bool B(string k) => o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.True;
            int I(string k) => o.TryGetProperty(k, out var v) && v.TryGetInt32(out var n) ? n : 0;

            var r = new NocAiResult
            {
                Legible = B("legible"),
                IsNocForm = B("is_noc_form"),
                EcodeMatch = S("ecode_match"),
                NameMatch = S("name_match"),
                DepartmentMatch = S("department_match"),
                DesignationMatch = S("designation_match"),
                DolMatch = S("dol_match"),
                StoreMgrSigned = B("store_mgr_signed"),
                AccountsSigned = B("accounts_signed"),
                LpSigned = B("lp_signed"),
                LobmSigned = B("lobm_signed"),
                NoDuesAllRows = S("no_dues_all_rows"),
                DuesPending = B("dues_pending"),
                SignatureCount = I("signature_count"),
                StoreStampPresent = B("store_stamp_present"),
                LpStampPresent = B("lp_stamp_present"),
                StampCount = I("stamp_count"),
                HandoverFilled = S("handover_filled"),
                ExtractedEcode = S("extracted_ecode"),
                ExtractedName = S("extracted_name"),
                ExtractedDepartment = S("extracted_department"),
                ExtractedDesignation = S("extracted_designation"),
                ExtractedDoj = S("extracted_date_of_joining"),
                ExtractedResignationDate = S("extracted_resignation_date"),
                ExtractedLastWorkingDate = S("extracted_last_working_date"),
                ExtractedRelievingDate = S("extracted_relieving_date"),
                Remarks = S("remarks"),
                Model = model,
                InputTokens = inTok,
                OutputTokens = outTok,
            };
            r.SignaturesPresent = r.StoreMgrSigned && r.LpSigned ? "yes" : (r.StoreMgrSigned || r.LpSigned || r.AccountsSigned || r.LobmSigned) ? "partial" : "no";
            r.Status = DeriveStatus(r);
            return r;
        }
    }
    public class NocReviewException : Exception
    {
        public bool Retryable { get; }
        public NocReviewException(string message, bool retryable = false) : base(message) { Retryable = retryable; }
    }
}

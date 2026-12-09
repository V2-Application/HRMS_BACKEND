using System.Threading.Channels;
using Microsoft.Data.SqlClient;

namespace HRMSAPI.Services.NocReview
{
    /// <summary>In-memory queue of NocReviewItem ids waiting for the AI check.</summary>
    public class NocReviewQueue
    {
        private readonly Channel<int> _ch = Channel.CreateUnbounded<int>();
        public ValueTask EnqueueAsync(int itemId) => _ch.Writer.WriteAsync(itemId);
        public ChannelReader<int> Reader => _ch.Reader;
    }

    /// <summary>
    /// Runs the AI check for queued items, 3 at a time. Rows are marked 'Queued' in the database before they
    /// are put on the queue, so after an app restart the worker picks them up again from the table.
    /// </summary>
    public class NocReviewWorker : BackgroundService
    {
        private const int Parallel = 3;
        private readonly NocReviewQueue _queue;
        private readonly NocReviewAi _ai;
        private readonly string _cs;
        private readonly ILogger<NocReviewWorker> _log;

        public NocReviewWorker(NocReviewQueue queue, NocReviewAi ai, IConfiguration config, ILogger<NocReviewWorker> log)
        {
            _queue = queue;
            _ai = ai;
            _cs = config.GetConnectionString("DefaultConnection")!;
            _log = log;
        }

        protected override async Task ExecuteAsync(CancellationToken stop)
        {
            try
            {
                // pick up rows left 'Queued' by a previous run (table may not exist yet on this DB)
                await using var con = new SqlConnection(_cs);
                await con.OpenAsync(stop);
                await using var cmd = new SqlCommand(
                    "IF OBJECT_ID('dbo.NocReviewItem','U') IS NOT NULL SELECT ItemId FROM dbo.NocReviewItem WHERE AiState = 'Queued' ORDER BY ItemId", con);
                await using var rd = await cmd.ExecuteReaderAsync(stop);
                while (await rd.ReadAsync(stop)) await _queue.EnqueueAsync(rd.GetInt32(0));
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                _log.LogWarning(ex, "NocReview: could not reload queued items");
            }

            var workers = Enumerable.Range(0, Parallel).Select(_ => RunAsync(stop));
            await Task.WhenAll(workers);
        }

        private async Task RunAsync(CancellationToken stop)
        {
            await foreach (var id in _queue.Reader.ReadAllAsync(stop))
            {
                try { await ProcessAsync(id, stop); }
                catch (OperationCanceledException) when (stop.IsCancellationRequested) { return; }
                catch (Exception ex) { _log.LogError(ex, "NocReview item {Id} failed unexpectedly", id); }
            }
        }

        private async Task ProcessAsync(int id, CancellationToken stop)
        {
            NocExpected? exp = null; string? url = null;
            await using (var con = new SqlConnection(_cs))
            {
                await con.OpenAsync(stop);
                await using var cmd = new SqlCommand(
                    "SELECT Ecode, EmployeeName, Department, Designation, StoreCode, Location, AttachmentUrl, DateOfLeaving FROM dbo.NocReviewItem WHERE ItemId = @id AND AiState = 'Queued'", con);
                cmd.Parameters.AddWithValue("@id", id);
                await using var rd = await cmd.ExecuteReaderAsync(stop);
                if (!await rd.ReadAsync(stop)) return; // already done / removed
                string? S(int i) => rd.IsDBNull(i) ? null : rd.GetString(i);
                exp = new NocExpected(rd.GetString(0), S(1), S(2), S(3), S(4), S(5), rd.IsDBNull(7) ? null : rd.GetDateTime(7));
                url = S(6);
            }

            for (int attempt = 1; ; attempt++)
            {
                try
                {
                    var r = await _ai.ReviewAsync(exp, url ?? "", stop);
                    await SaveResultAsync(id, r, stop);
                    return;
                }
                catch (NocReviewException ex) when (ex.Retryable && attempt < 4)
                {
                    await Task.Delay(TimeSpan.FromSeconds(20 * attempt), stop);
                }
                catch (Exception ex) when (ex is not OperationCanceledException || !stop.IsCancellationRequested)
                {
                    var msg = ex is NocReviewException ? ex.Message : "Unexpected error: " + ex.Message;
                    _log.LogWarning("NocReview item {Id}: {Msg}", id, msg);
                    await SaveErrorAsync(id, msg, stop);
                    return;
                }
            }
        }

        private async Task SaveResultAsync(int id, NocAiResult r, CancellationToken ct)
        {
            await using var con = new SqlConnection(_cs);
            await con.OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
UPDATE dbo.NocReviewItem SET
    AiState='Done', AiStatus=@st, IsNocForm=@noc, EcodeMatch=@em, NameMatch=@nm, DepartmentMatch=@dm, DesignationMatch=@gm,
    DolMatch=@dol, StoreMgrSigned=@sms, AccountsSigned=@acs, LpSigned=@lps, LobmSigned=@lbs, NoDuesAllRows=@nd, DuesPending=@dp,
    SignaturesPresent=@sp, SignatureCount=@sc, StoreStampPresent=@sst, LpStampPresent=@lst, StampCount=@stc, StampPresent=@stp, HandoverFilled=@hf,
    ExtractedEcode=@xe, ExtractedName=@xn, ExtractedDept=@xd, ExtractedDesg=@xg,
    ExtractedDoj=@xj, ExtractedResignDate=@xr, ExtractedLastWorking=@xl, ExtractedRelieving=@xv,
    AiRemarks=@rm, AiError=NULL, AiModel=@mo, AiInputTokens=@it, AiOutputTokens=@ot, AiReviewedOn=SYSUTCDATETIME()
WHERE ItemId=@id", con);
            object N(string? s, int max) => string.IsNullOrEmpty(s) ? DBNull.Value : (s.Length > max ? s[..max] : s);
            cmd.Parameters.AddWithValue("@id", id);
            cmd.Parameters.AddWithValue("@st", r.Status);
            cmd.Parameters.AddWithValue("@noc", r.IsNocForm);
            cmd.Parameters.AddWithValue("@em", r.EcodeMatch);
            cmd.Parameters.AddWithValue("@nm", r.NameMatch);
            cmd.Parameters.AddWithValue("@dm", r.DepartmentMatch);
            cmd.Parameters.AddWithValue("@gm", r.DesignationMatch);
            cmd.Parameters.AddWithValue("@dol", r.DolMatch);
            cmd.Parameters.AddWithValue("@sms", r.StoreMgrSigned);
            cmd.Parameters.AddWithValue("@acs", r.AccountsSigned);
            cmd.Parameters.AddWithValue("@lps", r.LpSigned);
            cmd.Parameters.AddWithValue("@lbs", r.LobmSigned);
            cmd.Parameters.AddWithValue("@nd", r.NoDuesAllRows);
            cmd.Parameters.AddWithValue("@dp", r.DuesPending);
            cmd.Parameters.AddWithValue("@sst", r.StoreStampPresent);
            cmd.Parameters.AddWithValue("@lst", r.LpStampPresent);
            cmd.Parameters.AddWithValue("@stc", r.StampCount);
            cmd.Parameters.AddWithValue("@xj", N(r.ExtractedDoj, 30));
            cmd.Parameters.AddWithValue("@xr", N(r.ExtractedResignationDate, 30));
            cmd.Parameters.AddWithValue("@xl", N(r.ExtractedLastWorkingDate, 30));
            cmd.Parameters.AddWithValue("@xv", N(r.ExtractedRelievingDate, 30));
            cmd.Parameters.AddWithValue("@sp", r.SignaturesPresent);
            cmd.Parameters.AddWithValue("@sc", r.SignatureCount);
            cmd.Parameters.AddWithValue("@stp", r.StampPresent);
            cmd.Parameters.AddWithValue("@hf", r.HandoverFilled);
            cmd.Parameters.AddWithValue("@xe", N(r.ExtractedEcode, 50));
            cmd.Parameters.AddWithValue("@xn", N(r.ExtractedName, 200));
            cmd.Parameters.AddWithValue("@xd", N(r.ExtractedDepartment, 200));
            cmd.Parameters.AddWithValue("@xg", N(r.ExtractedDesignation, 200));
            cmd.Parameters.AddWithValue("@rm", N(r.Remarks, 2000));
            cmd.Parameters.AddWithValue("@mo", r.Model);
            cmd.Parameters.AddWithValue("@it", r.InputTokens);
            cmd.Parameters.AddWithValue("@ot", r.OutputTokens);
            await cmd.ExecuteNonQueryAsync(ct);
        }

        private async Task SaveErrorAsync(int id, string msg, CancellationToken ct)
        {
            await using var con = new SqlConnection(_cs);
            await con.OpenAsync(ct);
            await using var cmd = new SqlCommand(
                "UPDATE dbo.NocReviewItem SET AiState='Error', AiError=@e, AiReviewedOn=SYSUTCDATETIME() WHERE ItemId=@id", con);
            cmd.Parameters.AddWithValue("@id", id);
            cmd.Parameters.AddWithValue("@e", msg.Length > 1000 ? msg[..1000] : msg);
            await cmd.ExecuteNonQueryAsync(ct);
        }
    }
}

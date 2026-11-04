using HRMSAPI.Controllers;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace HRMSAPI.Utility
{
    /// <summary>
    /// Employee Movement: once every approval is done there is no manual "Apply" step. Requests
    /// whose effective date is today or earlier are applied at final approval; the rest wait in
    /// "Approved" and this job writes them to the Employee Master when the date arrives.
    /// Runs 2 minutes after start-up, then daily at 00:15 local time. Same pattern as
    /// ScheduledShiftApplicationService.
    /// </summary>
    public class EmployeeMovementApplyService : IHostedService, IDisposable
    {
        private Timer? _startupTimer;
        private Timer? _dailyTimer;
        private readonly IConfiguration _config;
        private readonly ILogger<EmployeeMovementApplyService> _logger;
        private readonly SemaphoreSlim _executionLock = new(1, 1);
        private bool _isDisposed;

        private const int TARGET_HOUR = 0;
        private const int TARGET_MINUTE = 15;

        public EmployeeMovementApplyService(IConfiguration config, ILogger<EmployeeMovementApplyService> logger)
        {
            _config = config ?? throw new ArgumentNullException(nameof(config));
            _logger = logger ?? throw new ArgumentNullException(nameof(logger));
        }

        public Task StartAsync(CancellationToken cancellationToken)
        {
            var now = DateTime.Now;
            var next = new DateTime(now.Year, now.Month, now.Day, TARGET_HOUR, TARGET_MINUTE, 0, DateTimeKind.Local);
            if (now >= next) next = next.AddDays(1);

            _startupTimer = new Timer(_ => _ = RunAsync("start-up"), null, TimeSpan.FromMinutes(2), Timeout.InfiniteTimeSpan);
            _dailyTimer = new Timer(_ => _ = RunAsync("daily"), null, next - now, TimeSpan.FromDays(1));
            _logger.LogInformation("EmployeeMovementApplyService scheduled. Start-up run in 2 min, then daily at {H:00}:{M:00}.", TARGET_HOUR, TARGET_MINUTE);
            return Task.CompletedTask;
        }

        public Task StopAsync(CancellationToken cancellationToken)
        {
            _startupTimer?.Change(Timeout.Infinite, Timeout.Infinite);
            _dailyTimer?.Change(Timeout.Infinite, Timeout.Infinite);
            return Task.CompletedTask;
        }

        private async Task RunAsync(string trigger)
        {
            if (!await _executionLock.WaitAsync(0)) return;
            try
            {
                var cs = _config.GetConnectionString("DefaultConnection");
                if (string.IsNullOrWhiteSpace(cs)) return;
                var (applied, failed) = EmployeeMovementController.ApplyDueRequests(cs, msg => _logger.LogInformation("EmployeeMovement auto-apply: {Msg}", msg));
                _logger.LogInformation("EmployeeMovement auto-apply ({Trigger}): {Applied} applied, {Failed} not applied.", trigger, applied, failed);
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "EmployeeMovement auto-apply ({Trigger}) failed.", trigger);
            }
            finally
            {
                _executionLock.Release();
            }
        }

        public void Dispose()
        {
            if (_isDisposed) return;
            _startupTimer?.Dispose();
            _dailyTimer?.Dispose();
            _executionLock.Dispose();
            _isDisposed = true;
            GC.SuppressFinalize(this);
        }
    }
}

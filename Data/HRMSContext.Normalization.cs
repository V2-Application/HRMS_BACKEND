using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.EntityFrameworkCore;

namespace HRMSAPI.Data
{
    /// <summary>
    /// Normalizes identity/bank fields to UPPERCASE on every insert/update so they are always
    /// stored in caps regardless of which path saves them (candidate form / employee master form /
    /// updates / bulk / approval). Applies to Candidate, tblEmployee and tempTblEmployee.
    /// </summary>
    public partial class HRMSContext
    {
        private static string ToUpperTrim(string value) =>
            string.IsNullOrWhiteSpace(value) ? value : value.Trim().ToUpperInvariant();

        private void NormalizeUpperCaseFields()
        {
            foreach (var entry in ChangeTracker.Entries())
            {
                if (entry.State != EntityState.Added && entry.State != EntityState.Modified)
                    continue;

                // Every text field on these entities is stored UPPERCASE, not just PAN/bank.
                // Doing it here rather than at each call site means EVERY write path is covered
                // -- web forms, employee-master uploader, applicant uploader, approval flow,
                // bulk insert -- including any future one, with no chance of missing a site.
                //
                // Passwords, document paths/URLs, FaceData, RawText, *Json payloads and audit
                // columns are skipped inside UpperCaseNormalizer; see that class for why each
                // one would break if uppercased.
                switch (entry.Entity)
                {
                    case tblEmployee:
                    case Candidate:
                    case tempTblEmployee:
                    case tblExperience:
                    case tblQualification:
                    case tempTblExperience:
                    case tempTblQualification:
                    case tblEmployee_MedicalCard:
                        Utility.UpperCaseNormalizer.Apply(entry.Entity);
                        break;
                }

                // PAN / bank are additionally TRIMMED (the normalizer only changes case), so
                // keep these explicit — they were the original reason this hook exists.
                switch (entry.Entity)
                {
                    case tblEmployee e:
                        e.PAN_NO = ToUpperTrim(e.PAN_NO);
                        e.BANK_NAME = ToUpperTrim(e.BANK_NAME);
                        e.BANK_IFSC_CODE = ToUpperTrim(e.BANK_IFSC_CODE);
                        break;
                    case Candidate c:
                        c.PAN_NO = ToUpperTrim(c.PAN_NO);
                        c.BANK_NAME = ToUpperTrim(c.BANK_NAME);
                        c.BANK_IFSC_CODE = ToUpperTrim(c.BANK_IFSC_CODE);
                        break;
                    case tempTblEmployee t:
                        t.PAN_NO = ToUpperTrim(t.PAN_NO);
                        t.BANK_NAME = ToUpperTrim(t.BANK_NAME);
                        t.BANK_IFSC_CODE = ToUpperTrim(t.BANK_IFSC_CODE);
                        break;
                }
            }
        }

        // 19-Nov-2026: an employee who becomes active again must not keep the Last Working Day
        // (DateOfLeft) of the earlier exit. The Activate button already cleared it, but other
        // paths (DC employee form, bulk uploads) set IsActive = true and left the old date, so it
        // is enforced here for every save: IsActive false/null -> true clears DateOfLeft,
        // DOL_Reason and DeletedOn.
        private void ClearExitFieldsOnReactivation()
        {
            foreach (var entry in ChangeTracker.Entries<tblEmployee>())
            {
                if (entry.State != EntityState.Modified || entry.Entity.IsActive != true) continue;
                if (entry.Property(e => e.IsActive).OriginalValue == true) continue;
                entry.Entity.DateOfLeft = null;
                entry.Entity.DOL_Reason = null;
                entry.Entity.DeletedOn = null;
            }
        }

        // 20-Nov-2026: when an employee goes inactive (separation, Inactivate button, bulk upload,
        // employee form), the active employees reporting to them must not keep an inactive
        // reporting manager -- their ReportHeadEcode is blanked in the same save.
        private List<string> EcodesBeingInactivated()
        {
            var ecodes = new List<string>();
            foreach (var entry in ChangeTracker.Entries<tblEmployee>())
            {
                if (entry.State != EntityState.Modified || entry.Entity.IsActive == true) continue;
                if (entry.Property(e => e.IsActive).OriginalValue != true) continue;
                if (!string.IsNullOrWhiteSpace(entry.Entity.Ecode)) ecodes.Add(entry.Entity.Ecode.Trim());
            }
            return ecodes;
        }

        private static void BlankReportingManager(IEnumerable<tblEmployee> reportees, List<string> inactivated)
        {
            var now = DateTime.Now;
            foreach (var r in reportees)
            {
                // skip one that is itself being inactivated in this save (or already re-pointed)
                if (r.IsActive != true || inactivated.Contains(r.Ecode?.Trim() ?? "", StringComparer.OrdinalIgnoreCase)) continue;
                if (!inactivated.Contains(r.ReportHeadEcode?.Trim() ?? "", StringComparer.OrdinalIgnoreCase)) continue;
                r.ReportHeadEcode = null;
                r.UpdatedOn = now;
            }
        }

        private IQueryable<tblEmployee> ActiveReporteesOf(List<string> ecodes) =>
            tblEmployees.Where(x => x.IsActive == true && ecodes.Contains(x.ReportHeadEcode));

        private void ClearReportingManagerOfInactivated()
        {
            var ecodes = EcodesBeingInactivated();
            if (ecodes.Count == 0) return;
            BlankReportingManager(ActiveReporteesOf(ecodes).ToList(), ecodes);
        }

        private async Task ClearReportingManagerOfInactivatedAsync(CancellationToken ct)
        {
            var ecodes = EcodesBeingInactivated();
            if (ecodes.Count == 0) return;
            BlankReportingManager(await ActiveReporteesOf(ecodes).ToListAsync(ct), ecodes);
        }

        private void BeforeSave()
        {
            ClearExitFieldsOnReactivation();
            NormalizeUpperCaseFields();
        }

        public override int SaveChanges()
        {
            ClearReportingManagerOfInactivated();
            BeforeSave();
            return base.SaveChanges();
        }

        public override int SaveChanges(bool acceptAllChangesOnSuccess)
        {
            ClearReportingManagerOfInactivated();
            BeforeSave();
            return base.SaveChanges(acceptAllChangesOnSuccess);
        }

        public override async Task<int> SaveChangesAsync(CancellationToken cancellationToken = default)
        {
            await ClearReportingManagerOfInactivatedAsync(cancellationToken);
            BeforeSave();
            return await base.SaveChangesAsync(cancellationToken);
        }

        public override async Task<int> SaveChangesAsync(bool acceptAllChangesOnSuccess, CancellationToken cancellationToken = default)
        {
            await ClearReportingManagerOfInactivatedAsync(cancellationToken);
            BeforeSave();
            return await base.SaveChangesAsync(acceptAllChangesOnSuccess, cancellationToken);
        }
    }
}

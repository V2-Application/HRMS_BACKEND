# Store Attendance API — Reference

Store-wise attendance for V2 Parivar HRMS. One endpoint, callable as GET or POST.

**Base URL (production)**

```
https://v2parivar.v2retail.com:9987
```

**Endpoint**

```
GET   https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance
POST  https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance
```

GET and POST are the same endpoint and return identical results — GET takes query
parameters, POST takes a JSON body. Use whichever suits your client.

**Authentication:** none. Do not send an `Authorization` header.

---

## 1. Parameters

`stCode`, `month` and `year` are required. Everything else is optional; omitting an
optional filter means "no restriction on that field".

In GET, multi-select values are **comma-separated**. In POST they are **JSON arrays**.

| Parameter | GET name | POST name | Type | Required | Multi |
|---|---|---|---|---|---|
| Store code | `stCode` | `stCodes` | string | **Yes** | Yes |
| Month (1–12) | `month` | `month` | int | **Yes** | No |
| Year (4-digit) | `year` | `year` | int | **Yes** | No |
| Employee code | `eCode` | `eCodes` | string | No | Yes |
| Specific day(s) | `date` | `dates` | `yyyy-MM-dd` | No | Yes |
| Department | `department` | `departments` | string | No | Yes |
| Designation | `designation` | `designations` | string | No | Yes |
| Attendance status | `status` | `statuses` | string | No | Yes |
| Shift name | `shiftName` | `shiftNames` | string | No | Yes |
| Zone | — | `zoneIds` | int | No | Yes |
| Region | — | `regionIds` | int | No | Yes |
| Cluster | — | `clusterIds` | int | No | Yes |
| State | — | `stateIds` | int | No | Yes |
| On leave | `isOnLeave` | `isOnLeave` | bool | No | No |
| Regularised | `isRegularize` | `isRegularize` | bool | No | No |
| Holiday | `isHoliday` | `isHoliday` | bool | No | No |
| Active staff only | `activeEmployeesOnly` | `activeEmployeesOnly` | bool | No (default `true`) | No |
| Page number | `pageNumber` | `pageNumber` | int | No (default `1`) | No |
| Page size | `pageSize` | `pageSize` | int | No (default `500`, max `5000`) | No |
| Return total count | `includeTotal` | `includeTotal` | bool | No (default `true`) | No |

### Notes on behaviour

- **The month is always the window.** `month` + `year` define the date range
  (1st to last day of that month).
- **`date` narrows within that month.** Supply one or more days to get just those
  days. Every date must fall inside the selected month, otherwise the request is
  rejected — it is not silently ignored.
- **`activeEmployeesOnly` defaults to `true`**, returning only employees who are
  currently active in the HRMS employee master. Pass `false` to include leavers.
- **`includeTotal=false`** skips the row count, which roughly halves response time
  on large months. `totalRows` and `totalPages` then come back `null`.

---

## 2. Examples

Minimum — one store, one month:

```
https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance?stCode=DW01&month=9&year=2026
```

Several stores:

```
https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance?stCode=DW01,RH01,DW02&month=9&year=2026
```

Specific employees:

```
https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance?stCode=DW01&month=9&year=2026&eCode=V61363,V61022
```

Specific days:

```
https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance?stCode=DW01&month=9&year=2026&date=2026-09-01,2026-09-02
```

Paging through a large month:

```
https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance?stCode=DW01&month=9&year=2026&pageNumber=2&pageSize=1000&includeTotal=false
```

Everything at once:

```
https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance?stCode=DW01,RH01&month=9&year=2026&eCode=V61363&date=2026-09-15&department=Operations&status=Present&activeEmployeesOnly=true
```

POST equivalent:

```http
POST https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance
Content-Type: application/json

{
  "stCodes": ["DW01", "RH01"],
  "month": 9,
  "year": 2026,
  "eCodes": ["V61363"],
  "dates": ["2026-09-15"],
  "departments": [],
  "designations": [],
  "statuses": ["Present"],
  "shiftNames": [],
  "zoneIds": [],
  "regionIds": [],
  "clusterIds": [],
  "stateIds": [],
  "isOnLeave": null,
  "isRegularize": null,
  "isHoliday": null,
  "activeEmployeesOnly": true,
  "pageNumber": 1,
  "pageSize": 500,
  "includeTotal": true
}
```

curl:

```bash
curl "https://v2parivar.v2retail.com:9987/api/StoreAttendance/GetAttendance?stCode=DW01&month=9&year=2026&pageSize=100"
```

---

## 3. Response

```json
{
  "status": true,
  "message": "Attendance fetched successfully",
  "data": {
    "fromDate": "2026-09-01T00:00:00",
    "toDate": "2026-09-30T00:00:00",
    "pageNumber": 1,
    "pageSize": 500,
    "totalRows": 1256,
    "totalPages": 3,
    "returnedRows": 500,
    "rows": [ { "...": "one object per attendance row" } ]
  }
}
```

`fromDate`/`toDate` echo the window that was actually queried, so you can confirm
the month was interpreted as expected.

### 3.1 Row fields (46)

**Identity and org**

| Field | Type | Meaning |
|---|---|---|
| `empAttendanceId` | int | Attendance row id |
| `employeeId` | long | HRMS employee id |
| `employeeName` | string | Employee full name |
| `eCode` | string | Employee code (may contain padding — trim before comparing) |
| `attendanceDate` | date | The day this row covers |
| `stCode` | string | Store code |
| `locationName` | string | Store name |
| `departmentName` | string | Department |
| `designationName` | string | Designation |
| `machineType` | string | Source device type |

**Shift and holiday**

| Field | Type | Meaning |
|---|---|---|
| `shiftName` | string | Shift assigned that day |
| `shiftStartTime` | time | Shift start |
| `shiftEndTime` | time | Shift end |
| `isHoliday` | int | Non-zero when the day is a holiday |
| `holidayName` | string | Holiday name when applicable |

**Punches**

| Field | Type | Meaning |
|---|---|---|
| `punchIn` | time | First punch of the day |
| `punchOut` | time | Last punch of the day |
| `punch1` … `punch12` | string | Every individual punch, in order |
| `validPunchCount` | int | How many punches were counted as valid |
| `punchSource` | string | Where the punch came from |
| `location` | string | Raw device location recorded on the row |

**Regularisation and leave**

| Field | Type | Meaning |
|---|---|---|
| `regularizePunchIn` | time | Regularised in-time, when applicable |
| `regularizePunchOut` | time | Regularised out-time, when applicable |
| `isRegularize` | bool | Whether the day was regularised |
| `isOnLeave` | int | Non-zero when the employee was on leave |

**Totals and status**

| Field | Type | Meaning |
|---|---|---|
| `status` | string | Present / Absent / Half Day / Week Off etc. |
| `totalWorkingMinutes` | string | Minutes worked, as `HH:mm` |
| `lateMinutes` | int | Minutes late against the shift |
| `earlyMinutes` | int | Minutes of early departure |
| `totalWorkingDays` | decimal | Working-day credit for the row |
| `totalMonthlyWorkingHours` | string | Monthly working-hours total |

**Store hierarchy**

| Field | Type | Meaning |
|---|---|---|
| `zoneId` | int | Zone |
| `regionId` | int | Region |
| `clusterId` | int | Cluster |
| `stateId` | int | State |

---

## 4. Errors

All failures return HTTP 400 with `status: false` and a message naming the problem.

| Condition | Message |
|---|---|
| `stCode` missing or empty | `STCodes is required — supply at least one store code.` |
| `month` missing | `Month is required (1-12).` |
| `year` missing | `Year is required (four-digit).` |
| `month` outside 1–12 | `Month must be between 1 and 12.` |
| `year` not 4 digits | `Year must be a four-digit year.` |
| `date` outside the month | `Date 2026-07-15 is outside 2026-08. Every date must fall within the selected month.` |
| `date` unparseable | `'notadate' is not a valid date. Use yyyy-MM-dd.` |

```json
{ "status": false, "message": "Month is required (1-12)." }
```

HTTP 500 is returned only for an unexpected server fault; the message carries the
detail. HTTP 499 means the client disconnected before the query finished.

---

## 5. Paging

`pageSize` defaults to 500 and is capped at 5000 — a larger value is silently
reduced to 5000 rather than rejected, and the applied value comes back in
`data.pageSize`.

Ordering is stable (`attendanceDate`, `stCode`, `eCode`, `employeeId`), so pages
never overlap or skip rows. To walk a whole month:

1. Call with `pageNumber=1` and `includeTotal=true`; read `totalPages`.
2. Request `pageNumber=2..totalPages` with `includeTotal=false`.

Alternatively omit the count entirely and keep requesting pages until
`returnedRows` is less than `pageSize`.

---

## 6. Data source

Rows come from the materialised attendance table the HRMS attendance screens
themselves read. This API does not recompute attendance — it returns exactly what
HRMS shows. A row changes only when the attendance merge job rewrites it, so a
correction made in HRMS appears here once that job has run.

This endpoint is read-only; it cannot modify any HRMS data.

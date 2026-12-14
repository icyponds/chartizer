//! The date fields' quick dates (DateField.presetList): the start of this year and 1, 3, 5 and 10 years ago (at the
//! start of the day), in the zone of `now` (the device's).

use chrono::{DateTime, Datelike, NaiveDate, TimeZone};

/// (short label, Unix seconds, menu title), as the Mac lists them.
pub fn presets<T: TimeZone>(now: &DateTime<T>) -> Vec<(&'static str, i64, &'static str)> {
    let tz = now.timezone();
    let day = now.date_naive();
    let start = |d: NaiveDate| d.and_hms_opt(0, 0, 0).and_then(|t| tz.from_local_datetime(&t).earliest()).map(|t| t.timestamp()).unwrap_or(now.timestamp());
    // A year back on the same day (29 February: the 28th).
    let ago = |y: i32| NaiveDate::from_ymd_opt(day.year() - y, day.month(), day.day()).or_else(|| NaiveDate::from_ymd_opt(day.year() - y, day.month(), day.day() - 1)).unwrap_or(day);
    let ytd = NaiveDate::from_ymd_opt(day.year(), 1, 1).unwrap_or(day);
    vec![
        ("YTD", start(ytd), "Start of this year"),
        ("1Y", start(ago(1)), "1 year ago"),
        ("3Y", start(ago(3)), "3 years ago"),
        ("5Y", start(ago(5)), "5 years ago"),
        ("10Y", start(ago(10)), "10 years ago"),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quick_dates() {
        let tz = chrono_tz::America::New_York;
        let now = tz.with_ymd_and_hms(2028, 2, 29, 15, 30, 0).unwrap();
        let p = presets(&now);
        let day = |s: i64| chrono::DateTime::from_timestamp(s, 0).unwrap().with_timezone(&tz).format("%Y-%m-%d %H:%M").to_string();
        assert_eq!(p.iter().map(|x| x.0).collect::<Vec<_>>(), ["YTD", "1Y", "3Y", "5Y", "10Y"]);
        assert_eq!(day(p[0].1), "2028-01-01 00:00");
        assert_eq!(day(p[1].1), "2027-02-28 00:00");
        assert_eq!(day(p[4].1), "2018-02-28 00:00");
        assert_eq!(p[2].2, "3 years ago");
    }
}

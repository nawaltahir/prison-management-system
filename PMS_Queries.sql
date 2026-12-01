/* =====================================================
   Prison Management System - 15 queries (03_queries.sql)
   Run after PMS_Full_Setup.sql. Select one query at a time and press F5.
   Needs SQL Server 2017+ (STRING_AGG).
   Housing / occupancy / release-date queries are in the views
   (PMS_Programmability.sql), so they are not repeated here.
   ===================================================== */
USE PrisonManagementSystem;
GO

-- Q1.  All active inmates with their approximate age
SELECT inmate_id, name, gender,
       DATEDIFF(YEAR, date_of_birth, GETDATE()) AS age,
       admission_date
FROM Inmate
WHERE status = 'Active'
ORDER BY age DESC;

-- Q2.  Number of inmates by status
SELECT status, COUNT(*) AS inmates
FROM Inmate
GROUP BY status
ORDER BY inmates DESC;

-- Q3.  Each case with its offenses listed in one column
SELECT c.case_id, i.name AS inmate, c.status,
       STRING_AGG(o.title, ', ') AS offenses
FROM Case_File c
JOIN Inmate i        ON i.inmate_id   = c.inmate_id
JOIN Case_Offense co ON co.case_id    = c.case_id
JOIN Offense o       ON o.offense_id  = co.offense_id
GROUP BY c.case_id, i.name, c.status
ORDER BY c.case_id;

-- Q4.  Visit log: inmate, visitor, relation and the staff member who approved
SELECT v.visit_date, i.name AS inmate, vi.name AS visitor, vi.relation,
       s.name AS approved_by, v.status
FROM Visit v
JOIN Inmate  i  ON i.inmate_id   = v.inmate_id
JOIN Visitor vi ON vi.visitor_id = v.visitor_id
LEFT JOIN Staff s ON s.staff_id  = v.approved_by      -- LEFT: pending visits have no approver
ORDER BY v.visit_date DESC;

-- Q5.  Medical history with the treating doctor
SELECT i.name AS inmate, m.checkup_date, m.diagnosis, m.treatment, d.name AS doctor
FROM Medical_Record m
JOIN Inmate i ON i.inmate_id = m.inmate_id
JOIN Staff  d ON d.staff_id  = m.doctor_id
ORDER BY m.checkup_date DESC;

-- Q6.  Inmates involved in incidents, with incident type and who reported it
SELECT inc.incident_date, inc.type, i.name AS inmate, ii.involvement,
       s.name AS reported_by
FROM Incident_Inmate ii
JOIN Incident inc ON inc.incident_id = ii.incident_id
JOIN Inmate   i   ON i.inmate_id     = ii.inmate_id
JOIN Staff    s   ON s.staff_id      = inc.reported_by
ORDER BY inc.incident_date;

-- Q7.  Average and longest sentence (months) per offense category
SELECT o.category,
       COUNT(DISTINCT s.sentence_id) AS sentences,
       AVG(s.term_months * 1.0)      AS avg_months,
       MAX(s.term_months)            AS longest_months
FROM Offense o
JOIN Case_Offense co ON co.offense_id = o.offense_id
JOIN Sentence s      ON s.case_id     = co.case_id
GROUP BY o.category
ORDER BY avg_months DESC;

-- Q8.  Top 5 most frequent visitors
SELECT TOP 5 vi.name, vi.relation, COUNT(*) AS visits
FROM Visit v
JOIN Visitor vi ON vi.visitor_id = v.visitor_id
GROUP BY vi.name, vi.relation
ORDER BY visits DESC;

-- Q9. Doctor workload: checkups per doctor
SELECT d.name AS doctor, COUNT(*) AS checkups, MAX(m.checkup_date) AS last_checkup
FROM Medical_Record m
JOIN Staff d ON d.staff_id = m.doctor_id
GROUP BY d.name
ORDER BY checkups DESC;

-- Q10.  Inmates who have more than one case file
SELECT i.name, COUNT(*) AS cases
FROM Inmate i
JOIN Case_File c ON c.inmate_id = i.inmate_id
GROUP BY i.name, i.inmate_id
HAVING COUNT(*) > 1;

-- Q11.  Active inmates who have never received a visit
SELECT i.inmate_id, i.name, i.admission_date
FROM Inmate i
WHERE i.status = 'Active'
  AND NOT EXISTS (SELECT 1 FROM Visit v WHERE v.inmate_id = i.inmate_id);

-- Q12.  Cells holding more inmates than their capacity
SELECT b.block_name, ce.cell_no, ce.capacity, COUNT(*) AS occupants
FROM Cell ce
JOIN Block b            ON b.block_id = ce.block_id
JOIN Cell_Assignment ca ON ca.cell_id = ce.cell_id AND ca.to_date IS NULL
GROUP BY b.block_name, ce.cell_no, ce.capacity
HAVING COUNT(*) > ce.capacity;

-- Q13.  Staff who reported more incidents than the average reporter
SELECT s.name, s.role, COUNT(*) AS reported
FROM Incident inc
JOIN Staff s ON s.staff_id = inc.reported_by
GROUP BY s.name, s.role
HAVING COUNT(*) > (SELECT AVG(cnt * 1.0)
                   FROM (SELECT COUNT(*) AS cnt FROM Incident GROUP BY reported_by) t);

-- Q14.  Rank inmates by sentence length inside each block (window function)
SELECT b.block_name, i.name, s.term_months,
       RANK() OVER (PARTITION BY b.block_id ORDER BY s.term_months DESC) AS rank_in_block
FROM Inmate i
JOIN Case_File c        ON c.inmate_id  = i.inmate_id
JOIN Sentence s         ON s.case_id    = c.case_id
JOIN Cell_Assignment ca ON ca.inmate_id = i.inmate_id AND ca.to_date IS NULL
JOIN Cell ce            ON ce.cell_id   = ca.cell_id
JOIN Block b            ON b.block_id   = ce.block_id
ORDER BY b.block_name, rank_in_block;

-- Q15.  Most serious offense per inmate (top 10 by severity)
SELECT TOP 10 i.name, MAX(o.severity) AS max_severity,
       (SELECT TOP 1 o2.title FROM Case_File c2
         JOIN Case_Offense co2 ON co2.case_id = c2.case_id
         JOIN Offense o2 ON o2.offense_id = co2.offense_id
         WHERE c2.inmate_id = i.inmate_id ORDER BY o2.severity DESC) AS worst_offense
FROM Inmate i
JOIN Case_File c ON c.inmate_id = i.inmate_id
JOIN Case_Offense co ON co.case_id = c.case_id
JOIN Offense o ON o.offense_id = co.offense_id
GROUP BY i.name, i.inmate_id
ORDER BY max_severity DESC, i.name;

GO

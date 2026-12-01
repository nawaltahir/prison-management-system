"""Prison Management System - Flask front end (pyodbc + SQL Server)."""
import os
import pyodbc
from flask import Flask, render_template, request, redirect, url_for, flash

app = Flask(__name__)
app.secret_key = "change-me"          # needed for flash messages

# --- EDIT THIS: your SQL Server instance name as shown in SSMS ---
SERVER = os.environ.get("PMS_SERVER", r"localhost")
DRIVER = os.environ.get("PMS_DRIVER", "ODBC Driver 17 for SQL Server")
CONN_STR = (f"DRIVER={{{DRIVER}}};SERVER={SERVER};DATABASE=PrisonManagementSystem;"
            "Trusted_Connection=yes;TrustServerCertificate=yes;")


def query(sql, params=()):
    """Run a SELECT and return all rows."""
    with pyodbc.connect(CONN_STR) as conn:
        cur = conn.cursor()
        cur.execute(sql, params)
        return cur.fetchall()


@app.route("/")
def dashboard():
    status = query("SELECT status, COUNT(*) AS n FROM Inmate GROUP BY status ORDER BY n DESC")
    blocks = query("SELECT block_name, capacity, current_inmates, percent_full "
                   "FROM dbo.v_block_occupancy ORDER BY block_name")
    totals = query("SELECT (SELECT COUNT(*) FROM Inmate WHERE status='Active') AS active,"
                   " (SELECT COUNT(*) FROM Staff) AS staff,"
                   " (SELECT COUNT(*) FROM Visit WHERE status='Pending') AS pending")[0]
    return render_template("dashboard.html", status=status, blocks=blocks, totals=totals)


@app.route("/inmates")
def inmates():
    q = request.args.get("q", "").strip()
    rows = query("SELECT inmate_id, name, national_id, gender, age, status, block_name, cell_no "
                 "FROM dbo.v_inmate_overview WHERE name LIKE ? OR national_id LIKE ? "
                 "ORDER BY name", (f"%{q}%", f"%{q}%"))
    return render_template("inmates.html", rows=rows, q=q)


@app.route("/inmates/add", methods=["GET", "POST"])
def add_inmate():
    cells = query("SELECT b.block_name, c.cell_id, c.cell_no, dbo.fn_CellFreeSpace(c.cell_id) AS free "
                  "FROM Cell c JOIN Block b ON b.block_id = c.block_id "
                  "WHERE dbo.fn_CellFreeSpace(c.cell_id) > 0 ORDER BY b.block_name, c.cell_no")
    if request.method == "POST":
        f = request.form
        try:
            with pyodbc.connect(CONN_STR) as conn:
                cur = conn.cursor()
                cur.execute("SET NOCOUNT ON; DECLARE @id INT; "
                            "EXEC dbo.sp_AdmitInmate ?, ?, ?, ?, ?, @id OUTPUT; SELECT @id AS id;",
                            f["name"], f["national_id"], f["dob"], f["gender"], int(f["cell_id"]))
                new_id = cur.fetchone().id
                conn.commit()
            flash(f"Inmate admitted (ID {new_id}).", "success")
            return redirect(url_for("inmates"))
        except pyodbc.Error as e:
            flash(f"Could not admit inmate: {e.args[-1]}", "danger")
    return render_template("add_inmate.html", cells=cells)


@app.route("/inmates/<int:inmate_id>/release", methods=["POST"])
def release(inmate_id):
    try:
        with pyodbc.connect(CONN_STR) as conn:
            conn.execute("EXEC dbo.sp_ReleaseInmate ?", inmate_id)
            conn.commit()
        flash("Inmate released.", "success")
    except pyodbc.Error as e:
        flash(f"Could not release: {e.args[-1]}", "danger")
    return redirect(url_for("inmates"))


@app.route("/blocks")
def blocks():
    rows = query("SELECT block_name, capacity, current_inmates, free_beds, percent_full "
                 "FROM dbo.v_block_occupancy ORDER BY block_name")
    return render_template("blocks.html", rows=rows)


@app.route("/visits")
def visits():
    rows = query("SELECT v.visit_date, i.name AS inmate, vi.name AS visitor, vi.relation, "
                 "s.name AS approved_by, v.status FROM Visit v "
                 "JOIN Inmate i ON i.inmate_id = v.inmate_id "
                 "JOIN Visitor vi ON vi.visitor_id = v.visitor_id "
                 "LEFT JOIN Staff s ON s.staff_id = v.approved_by ORDER BY v.visit_date DESC")
    return render_template("visits.html", rows=rows)


@app.route("/audit")
def audit():
    rows = query("SELECT TOP 50 a.action_date, i.name, a.action, a.old_status, a.new_status "
                 "FROM Inmate_Audit a LEFT JOIN Inmate i ON i.inmate_id = a.inmate_id "
                 "ORDER BY a.action_date DESC")
    return render_template("audit.html", rows=rows)


if __name__ == "__main__":
    app.run(debug=True)

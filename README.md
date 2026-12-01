# PMS Flask front end
1. Run PMS_Full_Setup.sql, then PMS_Programmability.sql in SSMS.
2. In VS Code terminal (venv active): `pip install -r requirements.txt`
3. In app.py set SERVER to your SQL Server name (as shown in SSMS), e.g. `localhost\SQLEXPRESS`.
4. `python app.py` then open http://127.0.0.1:5000
Needs "ODBC Driver 17 (or 18) for SQL Server" installed. Change DRIVER if you have 18.

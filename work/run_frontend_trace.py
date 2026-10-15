import json
from test_session import TestSession


def main():
    session=TestSession().prepare()
    session.check_isolation()
    probe=session.compile_probe("frontend-trace.dylib",["frontend_trace.mm"])
    report=session.root/"frontend-startup.json"
    states=session.launch([report],probe=probe,environment={"SGOFF_FRONTEND_REPORT":str(report)})[0]
    print(json.dumps({"scope":"isolated startup state only; real keyboard acceptance uses make accept",
                      "states_recorded":len(states),"formal_source_used":False,"report":str(report)}))


if __name__=="__main__":main()

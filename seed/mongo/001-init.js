const dbName = "mydb";
const collName = "events";

const dbRef = db.getSiblingDB(dbName);

if (!dbRef.getCollectionNames().includes(collName)) {
  dbRef.createCollection(collName);
}
dbRef[collName].createIndex({ userId: 1 });

dbRef[collName].replaceOne(
  { _id: "evt-1" },
  { _id: "evt-1", event: "login", userId: 1, source: "seed" },
  { upsert: true }
);

dbRef[collName].replaceOne(
  { _id: "evt-2" },
  { _id: "evt-2", event: "purchase", userId: 2, source: "seed" },
  { upsert: true }
);

dbRef[collName].replaceOne(
  { _id: "evt-3" },
  { _id: "evt-3", event: "logout", userId: 3, source: "seed" },
  { upsert: true }
);

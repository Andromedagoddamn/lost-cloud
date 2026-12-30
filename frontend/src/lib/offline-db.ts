const DB_NAME = 'lostcloud-offline';
const STORE = 'tracks';

let dbPromise: Promise<IDBDatabase> | null = null;

function resetDb(expected?: Promise<IDBDatabase>): void {
  if (!expected || dbPromise === expected) dbPromise = null;
}

function openDb(): Promise<IDBDatabase> {
  if (dbPromise) return dbPromise;
  const promise = new Promise<IDBDatabase>((resolve, reject) => {
    let request: IDBOpenDBRequest;
    try {
      request = indexedDB.open(DB_NAME, 1);
    } catch (error) {
      resetDb(promise);
      reject(error);
      return;
    }
    request.onupgradeneeded = () => {
      if (!request.result.objectStoreNames?.contains?.(STORE)) {
        request.result.createObjectStore(STORE, { keyPath: 'id' });
      }
    };
    request.onsuccess = () => {
      const db = request.result;
      db.onclose = () => resetDb(promise);
      db.onabort = () => resetDb(promise);
      db.onversionchange = () => {
        resetDb(promise);
        db.close();
      };
      resolve(db);
    };
    request.onerror = () => {
      resetDb(promise);
      reject(request.error);
    };
    request.onblocked = () => {
      resetDb(promise);
      reject(new Error('Не удалось открыть офлайн-хранилище: закройте другие вкладки приложения.'));
    };
  });
  dbPromise = promise;
  return promise;
}

export async function dbRequest<T>(
  mode: IDBTransactionMode,
  operation: (store: IDBObjectStore) => IDBRequest<T>,
): Promise<T> {
  const execute = async (allowRetry: boolean): Promise<T> => {
    const db = await openDb();
    let tx: IDBTransaction;
    try {
      tx = db.transaction(STORE, mode);
    } catch (error) {
      resetDb();
      if (allowRetry) return execute(false);
      throw error;
    }
    return await new Promise<T>((resolve, reject) => {
      const request = operation(tx.objectStore(STORE));
      tx.oncomplete = () => resolve(request.result);
      tx.onabort = () => reject(tx.error || request.error || new Error('Ошибка офлайн-хранилища.'));
      tx.onerror = () => reject(tx.error || request.error || new Error('Ошибка офлайн-хранилища.'));
    });
  };
  return execute(true);
}

package org.treesitter.smoke;

import android.app.Activity;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;

import org.treesitter.TSLanguage;
import org.treesitter.TSNode;
import org.treesitter.TSParser;
import org.treesitter.TSTree;
import org.treesitter.TreeSitterJson;

/**
 * Minimal device smoke test: loads the core and the JSON language libraries with
 * {@code NativeUtils.loadLib} (i.e. {@code System.loadLibrary} on Android) and
 * parses a small document.
 *
 * <p>Results are written to logcat under the {@code TSSmoke} tag; {@code run.sh}
 * asserts on them.
 */
public class MainActivity extends Activity {
    private static final String TAG = "TSSmoke";

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        String abi = Build.SUPPORTED_ABIS.length > 0 ? Build.SUPPORTED_ABIS[0] : "unknown";
        Log.i(TAG, "TSSmoke START abi=" + abi + " sdk=" + Build.VERSION.SDK_INT);
        new Thread(this::runSmoke, "tree-sitter-smoke").start();
    }

    private void runSmoke() {
        try (TSParser parser = new TSParser();
             TSLanguage language = new TreeSitterJson()) {
            if (!parser.setLanguage(language)) {
                throw new IllegalStateException("TSParser.setLanguage returned false");
            }
            TSTree tree = parser.parseString(null, "{\"a\": [1, 2, 3]}");
            try {
                TSNode root = tree.getRootNode();
                String sexp = root.toString();
                if (sexp == null || !sexp.contains("object")) {
                    throw new IllegalStateException("Unexpected parse tree: " + sexp);
                }
                Log.i(TAG, "TSSmoke OK: " + sexp.replace('\n', ' '));
            } finally {
                tree.close();
            }
        } catch (Throwable t) {
            Log.e(TAG, "TSSmoke FAIL", t);
        } finally {
            Log.i(TAG, "TSSmoke DONE");
        }
    }
}

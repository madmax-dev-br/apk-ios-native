package dev.apknative.probe;

import android.app.Activity;
import android.os.Bundle;
import android.widget.ExpandableListView;
import android.widget.TextView;
import java.io.IOException;
import java.lang.reflect.*;
import java.net.URL;
import java.util.*;

/** Generic-type reflection, Proxy and class-loader resources, as Gson/Retrofit/DexGuard use them at launch. */
public class MainActivity extends Activity {
    abstract static class TypeToken<T> {
        final Type type;
        TypeToken() { type = ((ParameterizedType) getClass().getGenericSuperclass()).getActualTypeArguments()[0]; }
    }
    static class Holder<T> {
        List<? extends Number> nums;
        T value;
        Map<String, T>[] maps;
        List<? super Integer> sink;
        <K extends Comparable<K>> K pick(List<K> xs) throws IOException { return null; }
    }
    static class Item implements Comparable<Item> { public int compareTo(Item o) { return 0; } }
    interface Svc { int add(int a, int b); String name(); void boom(); long twice(long x); }

    private final StringBuilder out = new StringBuilder();
    private int fails = 0;

    private void check(String what, Object got, Object want) {
        boolean ok = Objects.equals(String.valueOf(got), String.valueOf(want));
        if (!ok) fails++;
        out.append(ok ? "OK   " : "FAIL ").append(what).append(ok ? "" : " = " + got + " (esperado " + want + ")").append('\n');
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        try { run(); } catch (Throwable t) { fails++; out.append("EXCEÇÃO ").append(t).append('\n'); }
        String summary = (fails == 0 ? "PROBE OK" : "PROBE FALHOU (" + fails + ")") + "\n" + out;
        System.out.println(summary);
        TextView tv = new TextView(this);
        tv.setText(summary);
        tv.setTextSize(11);
        setContentView(tv);
    }

    private void run() throws Exception {
        Type t = new TypeToken<Map<String, List<Integer>>>() {}.type;
        check("TypeToken", t, "java.util.Map<java.lang.String, java.util.List<java.lang.Integer>>");
        check("raw", ((ParameterizedType) t).getRawType(), Map.class);
        Type t2 = new TypeToken<Map<String, List<Integer>>>() {}.type;
        check("PT.equals", t.equals(t2), true);
        check("PT.hashCode", t.hashCode() == t2.hashCode(), true);
        check("Class é Type", (Object) String.class instanceof Type, true);
        check("superclass não genérica", Item.class.getGenericSuperclass(), Object.class);
        check("interfaces genéricas", Arrays.toString(Item.class.getGenericInterfaces()), "[java.lang.Comparable<dev.apknative.probe.MainActivity$Item>]");
        check("type params", Arrays.toString(Holder.class.getTypeParameters()), "[T]");

        check("campo wildcard", Holder.class.getDeclaredField("nums").getGenericType(), "java.util.List<? extends java.lang.Number>");
        check("campo super", Holder.class.getDeclaredField("sink").getGenericType(), "java.util.List<? super java.lang.Integer>");
        Type tv = Holder.class.getDeclaredField("value").getGenericType();
        check("campo T", tv instanceof TypeVariable && ((TypeVariable<?>) tv).getGenericDeclaration() == Holder.class, true);
        Type arr = Holder.class.getDeclaredField("maps").getGenericType();
        check("GenericArrayType", arr instanceof GenericArrayType ? arr.toString() : "não", "java.util.Map<java.lang.String, T>[]");

        Method pick = Holder.class.getDeclaredMethod("pick", List.class);
        check("retorno K", pick.getGenericReturnType(), "K");
        check("limite de K", pick.getTypeParameters()[0].getBounds()[0], "java.lang.Comparable<K>");
        check("parâmetro", pick.getGenericParameterTypes()[0], "java.util.List<K>");
        check("throws", Arrays.toString(pick.getExceptionTypes()), "[class java.io.IOException]");

        InvocationHandler h = (proxy, m, args) -> {
            switch (m.getName()) {
                case "add": return (Integer) args[0] + (Integer) args[1];
                case "name": return "svc";
                case "twice": return (Long) args[0] * 2;
                case "boom": throw new IOException("checked");
                case "toString": return "proxy!";
                case "hashCode": return 42;
                case "equals": return proxy == args[0];
            }
            return null;
        };
        Svc s = (Svc) Proxy.newProxyInstance(Svc.class.getClassLoader(), new Class<?>[]{Svc.class}, h);
        check("proxy add", s.add(2, 3), 5);
        check("proxy long", s.twice(21L), 42L);
        check("proxy name", s.name(), "svc");
        check("proxy toString", s.toString(), "proxy!");
        check("proxy hashCode", s.hashCode(), 42);
        check("proxy equals", s.equals(s), true);
        check("isProxyClass", Proxy.isProxyClass(s.getClass()), true);
        check("getInvocationHandler", Proxy.getInvocationHandler(s) == h, true);
        String boom;
        try { s.boom(); boom = "nada"; } catch (UndeclaredThrowableException e) { boom = "Undeclared(" + e.getUndeclaredThrowable().getMessage() + ")"; }
        check("checked não declarada", boom, "Undeclared(checked)");

        URL u = getClass().getResource("/AndroidManifest.xml");
        check("getResource", u != null && u.getPath().endsWith("base.apk!/AndroidManifest.xml"), true);
        check("getResource ausente", getClass().getResource("/nao-existe.txt"), null);

        long packed = ExpandableListView.getPackedPositionForChild(3, 7);
        check("packed child", ExpandableListView.getPackedPositionChild(packed), 7);
        check("packed group", ExpandableListView.getPackedPositionGroup(packed), 3);
        check("packed type", ExpandableListView.getPackedPositionType(packed), 1);
        check("packed null", ExpandableListView.getPackedPositionChild(0xFFFFFFFFL), -1);
    }
}

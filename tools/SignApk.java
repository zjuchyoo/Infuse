// 给安卓安装包签名（v2，最低安卓 8 用不到 v1），用 Maven Central 上的 apksig 库，不需要安卓开发包。
// 用法：java -cp apksig.jar tools/SignApk.java <没签名.apk> <输出.apk> <签名文件.p12> <密码文件>
import com.android.apksig.ApkSigner;
import com.android.apksig.ApkVerifier;
import java.io.File;
import java.io.FileInputStream;
import java.nio.file.Files;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.List;

public class SignApk {
    public static void main(String[] args) throws Exception {
        File in = new File(args[0]);
        File out = new File(args[1]);
        char[] password = new String(Files.readAllBytes(new File(args[3]).toPath()), "UTF-8").trim().toCharArray();
        KeyStore store = KeyStore.getInstance("PKCS12");
        try (FileInputStream stream = new FileInputStream(args[2])) {
            store.load(stream, password);
        }
        String alias = store.aliases().nextElement();
        PrivateKey key = (PrivateKey) store.getKey(alias, password);
        X509Certificate cert = (X509Certificate) store.getCertificate(alias);
        ApkSigner.SignerConfig config = new ApkSigner.SignerConfig.Builder("nyx", key, List.of(cert)).build();
        new ApkSigner.Builder(List.of(config))
            .setInputApk(in)
            .setOutputApk(out)
            .setMinSdkVersion(26)
            .setV1SigningEnabled(false) // 安卓 7 起只看 v2；老的 v1 签名代码在新版 Java 上跑不了
            .setV2SigningEnabled(true)
            .setCreatedBy("Nyx")
            .build()
            .sign();
        ApkVerifier.Result result = new ApkVerifier.Builder(out).build().verify();
        System.out.println("verified=" + result.isVerified() + " v1=" + result.isVerifiedUsingV1Scheme() + " v2=" + result.isVerifiedUsingV2Scheme());
        for (Object error : result.getErrors()) System.out.println("error: " + error);
        if (!result.isVerified()) System.exit(1);
    }
}

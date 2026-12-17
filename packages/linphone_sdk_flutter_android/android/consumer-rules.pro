# The public SDK dispatcher resolves only generated, allowlisted Java signatures.
# Keep SDK interface and enum names used by that pinned catalog through R8.
-keep public interface org.linphone.core.** { public *; }
-keep public class org.linphone.core.** { public *; }

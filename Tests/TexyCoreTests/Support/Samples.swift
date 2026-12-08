import Foundation

func cf(_ e: CFStringEncodings) -> String.Encoding {
    String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
}

/// Natural-language paragraphs (400+ characters each) for statistical encoding detection tests.
enum Samples {
    static let english = """
    The quick brown fox is a famous pangram, but real writing is rarely so tidy. A text editor spends most of its life \
    handling ordinary prose: notes, letters, source code, configuration files and logs that someone wrote years ago on \
    a machine that no longer exists. When such a file is opened, the editor has to guess how the bytes map to \
    characters, and a wrong guess turns a perfectly good document into a wall of nonsense. Good software makes that \
    guess quietly and correctly, and lets the person get on with reading and editing what they came to read and edit.
    """

    static let russian = """
    Москва является столицей Российской Федерации и крупнейшим городом страны. Она расположена на реке Москве, в \
    центре Восточно-Европейской равнины. Первое упоминание о городе относится к тысяча сто сорок седьмому году. За \
    прошедшие века Москва пережила множество событий: пожары, нашествия, революции и бурный рост в двадцатом веке. \
    Сегодня это огромный мегаполис с развитой системой метрополитена, множеством театров, музеев и университетов. \
    Каждый год сюда приезжают миллионы туристов, чтобы увидеть Красную площадь, Кремль и собор Василия Блаженного, а \
    также прогуляться по тихим бульварам и старым переулкам, где до сих пор живёт дух прежней эпохи.
    """

    static let ukrainian = """
    Київ є столицею України та одним із найстаріших міст Східної Європи. Він розташований на берегах Дніпра, і саме \
    ця велична ріка завжди визначала його історію та характер. Згідно з літописами, місто засноване понад півтори \
    тисячі років тому. Протягом століть Київ був центром Київської Русі, пережив татарські походи, литовське та \
    польське панування, а в двадцятому столітті пройшов крізь війни й відбудову. Сьогодні це сучасне європейське \
    місто з прекрасними парками, золотими банями Лаври, яскравими фестивалями та гостинними людьми, які пишаються \
    своєю мовою, своїми піснями і своєю багатою культурною спадщиною.
    """

    static let danish = """
    København er Danmarks hovedstad og landets største by. Byen ligger på øerne Sjælland og Amager, og den har været \
    et vigtigt knudepunkt for handel og søfart i mange hundrede år. Mange besøgende elsker de smukke kanaler i \
    Nyhavn, de grønne parker og den hyggelige stemning i de små caféer. Om sommeren cykler både børn og voksne rundt \
    i gaderne, og om aftenen mødes familier og venner for at spise æbleskiver, rugbrød og frisk fisk. Vejret kan være \
    køligt og blæsende, men københavnerne lader sig ikke ødelægge af lidt regn, for der er altid en bageri eller en \
    bogbutik i nærheden, hvor man kan søge ly og få en kop varm kaffe.
    """

    static let german = """
    Die Stadt Köln liegt am Rhein und ist besonders für ihren gewaltigen Dom bekannt, dessen Bau mehrere Jahrhunderte \
    gedauert hat. Über die Jahre sind viele Besucher aus aller Welt gekommen, um die prächtigen Fenster und die \
    filigranen Türme zu bewundern. Außerdem gilt die Stadt als Zentrum des Karnevals, der jedes Jahr im Frühling mit \
    bunten Umzügen, Musik und Kostümen gefeiert wird. Wer gern spazieren geht, findet am Ufer schöne Wege, und wer \
    lieber im Warmen sitzt, kann in einer der gemütlichen Brauereien ein kühles Kölsch trinken. Für Größe und Vielfalt \
    sorgen zudem die zahlreichen Museen, Galerien und Märkte, die täglich Gäste anlocken.
    """

    static let polish = """
    Kraków jest jednym z najstarszych i najpiękniejszych miast w Polsce. Przez wiele wieków był stolicą kraju, a \
    dziś przyciąga turystów z całego świata swoją wyjątkową atmosferą. Spacerując po Rynku Głównym, można podziwiać \
    Sukiennice, Kościół Mariacki oraz hejnał grany każdego dnia z wysokiej wieży. Na wzgórzu wawelskim znajduje się \
    zamek królewski, w którym przez stulecia mieszkali władcy państwa. Studenci Uniwersytetu Jagiellońskiego dodają \
    miastu młodzieńczej energii, a liczne kawiarnie, księgarnie i teatry sprawiają, że łatwo tu spędzić wiele \
    godzin, zapominając o upływającym czasie, zmęczeniu i codziennych kłopotach.
    """

    static let czech = """
    Praha je hlavní město České republiky a leží na řece Vltavě. Je proslulá svými historickými památkami, mezi které \
    patří Pražský hrad, Karlův most a Staroměstský orloj. Každý rok sem přijíždějí miliony návštěvníků, kteří se \
    chtějí projít úzkými uličkami, ochutnat tradiční knedlíky se zelím nebo si vychutnat sklenici výborného piva. \
    Město se může pochlubit také bohatým kulturním životem: v divadlech, koncertních síních a galeriích se po celý \
    rok střídají představení, výstavy a festivaly. Když se večer rozsvítí lampy a zlatá světla se odrážejí v řece, \
    zdá se, že se čas na chvíli zastavil a že všechny starosti zůstaly někde daleko za městem.
    """

    static let greek = """
    Η Αθήνα είναι η πρωτεύουσα της Ελλάδας και μία από τις αρχαιότερες πόλεις του κόσμου. Στην καρδιά της πόλης \
    ορθώνεται ο ιερός βράχος της Ακρόπολης, όπου βρίσκεται ο Παρθενώνας, ένα μνημείο που εμπνέει θαυμασμό εδώ και \
    χιλιάδες χρόνια. Οι επισκέπτες περπατούν στα στενά δρομάκια της Πλάκας, πίνουν ελληνικό καφέ και απολαμβάνουν το \
    φως του ήλιου που λούζει τα λευκά σπίτια. Η φιλοσοφία, το θέατρο και η δημοκρατία γεννήθηκαν σε αυτό το μέρος, \
    και η κληρονομιά τους συνεχίζει να επηρεάζει τον σύγχρονο πολιτισμό. Το βράδυ, οι ταβέρνες γεμίζουν με φίλους, \
    μουσική και γέλια, και η πόλη δείχνει το πιο φιλόξενο πρόσωπό της.
    """

    static let japanese = """
    東京は日本の首都であり、世界でも有数の大都市として知られています。古くは江戸と呼ばれ、徳川幕府の中心地として \
    栄えました。現在では、高層ビルが立ち並ぶ新宿や渋谷、歴史ある浅草寺や皇居など、さまざまな顔を持つ街です。 \
    電車やバスなどの公共交通機関がよく発達しており、観光客でも簡単に移動することができます。春には桜の花が咲き、 \
    多くの人々が公園に集まって花見を楽しみます。また、日本料理の寿司やラーメン、天ぷらなども人気があり、世界中から \
    食べ物を目当てに訪れる人も少なくありません。四季の移り変わりを感じながら、静かな庭園を散歩するのも素敵です。 \
    夏には各地で盛大な花火大会や祭りが開かれ、浴衣を着た人々が川沿いに集まります。秋になると、寺や神社の周りの木々が \
    赤や黄色に染まり、多くの写真愛好家がカメラを片手に訪れます。冬の澄んだ空気の中で見る富士山の姿は格別で、遠くから \
    眺めているだけでも心が静かに落ち着いてくるような、不思議な力を持っています。
    """

    static let chineseSimplified = """
    北京是中华人民共和国的首都，也是一座拥有三千多年历史的文化名城。故宫、天坛、颐和园和长城等著名景点每年吸引着 \
    数以百万计的游客。这座城市不仅有雄伟的古代建筑，还有现代化的高楼大厦和繁忙的地铁网络。春天的时候，公园里的 \
    花朵盛开，人们喜欢在湖边散步、打太极拳或者下棋。北京的饮食也非常有名，烤鸭、炸酱面和各种小吃让人回味无穷。 \
    随着经济的发展，这里的科技公司和大学越来越多，年轻人从全国各地来到这里学习和工作，追求自己的梦想，也让这座 \
    古老的城市始终充满活力和希望。 \
    夏天的夜晚，胡同里的老人们摇着蒲扇，坐在树下聊天，孩子们在一旁追逐嬉戏。秋天是北京最美的季节，天高云淡，香山的 \
    红叶像火一样燃烧，吸引了无数的摄影爱好者。冬天虽然寒冷干燥，但一场大雪过后，紫禁城的红墙黄瓦披上银装，更显得庄严 \
    而神秘，让每一个见到它的人都久久不愿离去。 \
    这座城市的博物馆和剧院也值得一去，无论是欣赏京剧的唱腔，还是在胡同深处的茶馆里听一段评书，都能感受到浓浓的老北京风情。
    """

    static let chineseTraditional = """
    臺北是臺灣的首都，也是全島政治、經濟與文化的中心。這座城市四面環山，氣候溫暖潮濕，夏天常有午後雷陣雨。故宮 \
    博物院收藏了許多珍貴的中國古代文物，每年吸引大批遊客前來參觀。夜市是臺北最具特色的風景之一，小吃攤販提供 \
    珍珠奶茶、滷肉飯、臭豆腐和各式各樣的點心，讓人流連忘返。捷運系統乾淨又便利，市民可以輕鬆地往返於各個區域。 \
    週末的時候，許多家庭會到陽明山賞花，或是到河濱公園騎腳踏車，享受悠閒的時光。這裡的人們親切而熱情，總是樂意 \
    為遠道而來的旅客指路，並推薦自己最愛的餐廳。 \
    每逢農曆新年，街上掛滿紅色的燈籠，廟宇裡擠滿了祈福的信眾，空氣中瀰漫著香火與鞭炮的氣味。到了秋天，中秋節的夜晚， \
    全家人聚在陽臺或公園烤肉賞月，孩子們提著燈籠到處奔跑。無論是在忙碌的上班日還是悠閒的假期，這座城市都以它獨有的 \
    溫暖與活力，讓每一位來訪的人留下難忘的回憶。 \
    這裡的書店與咖啡館也很受歡迎，許多人喜歡在午後挑一本好書，點一杯熱茶，靜靜地度過一個安穩而愜意的下午。
    """

    static let korean = """
    서울은 대한민국의 수도이며 한강을 끼고 발전해 온 거대한 도시입니다. 오백 년이 넘는 조선 시대의 역사를 간직한 \
    경복궁과 창덕궁은 오늘날에도 많은 관광객이 찾는 명소입니다. 한편 강남과 홍대 같은 지역에서는 젊은 사람들이 \
    모여 음악을 즐기고 새로운 유행을 만들어 냅니다. 지하철과 버스가 잘 연결되어 있어서 어디든지 편리하게 이동할 \
    수 있습니다. 김치찌개, 비빔밥, 불고기 같은 전통 음식은 물론이고 길거리에서 파는 떡볶이와 호떡도 인기가 많습니다. \
    가을에는 단풍이 곱게 물들어 산책하기에 더없이 좋은 계절이 됩니다. \
    겨울이 오면 한강 주변은 하얀 눈으로 덮이고, 사람들은 따뜻한 어묵 국물과 호떡을 먹으며 추위를 이겨 냅니다. 봄에는 \
    여의도 윤중로에 벚꽃이 활짝 피어 수많은 시민이 가족과 친구들과 함께 꽃구경을 나옵니다. 사계절이 뚜렷한 이 나라의 \
    수도에서는 어느 계절에 방문하더라도 저마다 다른 아름다움과 이야기를 만날 수 있습니다.
    """
}
